# The hosted projects' hubs as pods in a Kubernetes namespace (`[slate.hosted.containers.kubernetes]`,
# see `HubCluster`): the same hubs as hosted_containers.jl runs under Docker, with the same start on
# demand, idle stop, limits and confinement.
#
# A project's hub is a Deployment of one pod, a Service in front of it and a Secret holding the secret it
# shares with the knowledge base; its environment is built once by a Job. Every project's box is on one
# shared volume claim, which the knowledge base's own pod mounts at `boxes`, so it reads the notebooks
# there as it does under Docker; each hub mounts only its own project's folders from it. A stopped hub's
# Deployment is kept, scaled to no pods.

"The API's address, the token it is called with and the namespace, from `c`."
function kube_target(c::HubCluster)
    token = startswith(c.token, "file:") ? (f = c.token[6:end]; isfile(f) ? String(strip(read(f, String))) : "") : c.token
    isempty(token) && error("No token for the cluster's API: $(startswith(c.token, "file:") ? c.token[6:end] * " is missing or empty" : "none given")")
    return (; api = c.api, token, ns = c.namespace)
end

"One call to the cluster's API: `(; status, body)`, the body parsed where it is JSON. `status` 0 when it was not reached."
function _kube_http(t, method::AbstractString, path::AbstractString, body = nothing;
                    content_type::AbstractString = "application/json", query::AbstractString = "")
    headers = ["Authorization" => "Bearer " * t.token, "Accept" => "application/json"]
    payload = body === nothing ? UInt8[] : body isa AbstractString ? body : JSON.json(body)
    body === nothing || push!(headers, "Content-Type" => content_type)
    r = try
        HTTP.request(String(method), t.api * path * (isempty(query) ? "" : "?" * query), headers, payload;
                     status_exception = false, retry = false, connect_timeout = 10, readtimeout = 60)
    catch e
        return (; status = 0, body = sprint(showerror, e))
    end
    text = String(r.body)
    parsed = startswith(lstrip(text), '{') ? (try JSON.parse(text) catch; text end) : text
    return (; status = Int(r.status), body = parsed)
end
"How the knowledge base calls the cluster's API; replaced in tests."
const KUBE = Ref{Function}(_kube_http)
kube(t, method, path, body = nothing; kw...) = KUBE[](t, method, path, body; kw...)

"The API's reason for an answer that is not a success, for an error message."
kube_reason(r) = r.body isa AbstractDict ? string(get(r.body, "message", r.status)) : first(string(r.body), 300)

# Where each kind of object is.
kube_path(t, kind::Symbol, name::AbstractString = "") =
    (kind === :deployment ? "/apis/apps/v1/namespaces/$(t.ns)/deployments" :
     kind === :job ? "/apis/batch/v1/namespaces/$(t.ns)/jobs" :
     kind === :service ? "/api/v1/namespaces/$(t.ns)/services" :
     kind === :secret ? "/api/v1/namespaces/$(t.ns)/secrets" :
     kind === :pod ? "/api/v1/namespaces/$(t.ns)/pods" : error("No such kind: $kind")) * (isempty(name) ? "" : "/" * name)

"""
    kube_apply!(t, kind, object)

Make `object` in the cluster as it is given, or bring the one there to it (server-side apply, as the
knowledge base's own field manager); an error when the API refuses.
"""
function kube_apply!(t, kind::Symbol, object::AbstractDict)
    r = kube(t, "PATCH", kube_path(t, kind, object["metadata"]["name"]), object;
             content_type = "application/apply-patch+yaml", query = "fieldManager=zemi&force=true")
    200 <= r.status < 300 || error("The cluster did not take the hub's $kind: " * kube_reason(r))
    return r.body
end

"Memory in Kubernetes' units, from Docker's (`6g` is `6Gi`)."
function kube_memory(m::AbstractString)
    d = match(r"^(\d+)([kmg]?)$", lowercase(m))
    return d === nothing ? String(m) : d[1] * get(Dict("k" => "Ki", "m" => "Mi", "g" => "Gi"), d[2], "")
end

"The labels of `project`'s hub's pods, or its environment build's with `setup`."
hub_labels(hc::HubContainers, project::AbstractString; setup::Bool = false) =
    Dict("app" => hub_container_name(hc, project) * (setup ? "-setup" : ""), "app.kubernetes.io/managed-by" => "zemi")

"""
    hub_pod_spec(s, project, task) -> Dict

The pod `project`'s hub runs in (`task` `:hub`), or its environment is built in (`:setup`): its own
project's folders from the boxes' claim, the image's root read-only, no capabilities, no service
account token, given its project's `memory_request` and `cpus_request` and at most its `memory` and
`cpus` (see `hub_size`), as the knowledge base's user.
"""
function hub_pod_spec(s::SlateConfig, project::AbstractString, task::Symbol)
    hc, c, p = s.containers, s.containers.cluster, uppercase(String(project))
    uid, size = hub_uid(hc), hub_size(hc, p)
    box(at, folder) = Dict("name" => "boxes", "mountPath" => at, "subPath" => lowercase(p) * "/" * folder)
    # The project's depot first, for what its notebooks add, then the one an image may carry its hub's
    # environment compiled in (see setup.jl).
    env = [Dict("name" => k, "value" => v) for (k, v) in ("JULIA_DEPOT_PATH" => "/depot:/opt/hub/depot:", "JULIA_PROJECT" => "/env",
           "HOME" => "/home/slate", "KAIMONSLATE_HOME" => "/home/slate/.kaimonslate", "KAIMON_CACHE_DIR" => "/home/slate/.cache/kaimon")]
    container = Dict{String,Any}(
        "name" => "hub", "image" => hc.image, "imagePullPolicy" => "IfNotPresent",
        "command" => ["julia", "--startup-file=no", task === :setup ? "/scripts/setup.jl" : "/scripts/hub.jl"],
        "env" => env,
        "volumeMounts" => [box("/env", "env"), box("/depot", "depot"), box("/home/slate", "home"), box("/notebooks", "notebooks"),
                           Dict("name" => "tmp", "mountPath" => "/tmp")],
        # The user on the container: some clusters' admission takes it off a workload's pod-wide settings.
        "securityContext" => Dict("runAsUser" => uid, "runAsGroup" => uid, "allowPrivilegeEscalation" => false,
                                  "readOnlyRootFilesystem" => true, "capabilities" => Dict("drop" => ["ALL"])),
        "resources" => Dict("requests" => Dict("cpu" => string(size.cpus_request), "memory" => kube_memory(size.memory_request)),
                            # No CPU limit with cpus 0: the pod uses what of the node's CPU is free.
                            "limits" => size.cpus > 0 ? Dict("cpu" => string(size.cpus), "memory" => kube_memory(size.memory)) :
                                                        Dict("memory" => kube_memory(size.memory))))
    if task === :hub
        host = slate_host(s, p)
        append!(env, [Dict("name" => k, "value" => v) for (k, v) in ("KAIMONSLATE_HOSTED_CHECK" => "https://$host/.zemi/check",
                      # Its Service's name too, by which the knowledge base asks it (see `hubs`).
                      "KAIMONSLATE_ALLOWED_HOSTS" => host * "," * hub_container_name(hc, p),
                      "HUB_PORT" => string(c.port), "HUB_PROJECT" => p,
                      "KAIMONSLATE_JOIN_DIR" => "/notebooks/$p/rooms")])
        container["envFrom"] = [Dict("secretRef" => Dict("name" => hub_container_name(hc, p) * "-secret"))]
        container["ports"] = [Dict("name" => "hub", "containerPort" => c.port)]
        container["readinessProbe"] = Dict("tcpSocket" => Dict("port" => c.port), "periodSeconds" => 5)
    end
    spec = Dict{String,Any}(
        "securityContext" => Dict("runAsNonRoot" => true),
        "automountServiceAccountToken" => false, "enableServiceLinks" => false,
        "containers" => [container],
        "volumes" => [Dict("name" => "boxes", "persistentVolumeClaim" => Dict("claimName" => c.claim)),
                      Dict("name" => "tmp", "emptyDir" => Dict("sizeLimit" => "2Gi"))])
    isempty(c.pull_secret) || (spec["imagePullSecrets"] = [Dict("name" => c.pull_secret)])
    task === :setup && (spec["restartPolicy"] = "Never")
    return spec
end

kube_meta(name, labels) = Dict("name" => name, "labels" => labels)

"The Deployment, Service and Secret of `project`'s hub, and the Job that builds its environment."
function hub_objects(s::SlateConfig, project::AbstractString)
    hc, c, p = s.containers, s.containers.cluster, uppercase(String(project))
    name, labels, setup = hub_container_name(hc, p), hub_labels(hc, p), hub_labels(hc, p; setup = true)
    deployment = Dict("apiVersion" => "apps/v1", "kind" => "Deployment", "metadata" => kube_meta(name, labels),
        "spec" => Dict("replicas" => 1, "strategy" => Dict("type" => "Recreate"), "selector" => Dict("matchLabels" => labels),
                       "template" => Dict("metadata" => Dict("labels" => labels), "spec" => hub_pod_spec(s, p, :hub))))
    service = Dict("apiVersion" => "v1", "kind" => "Service", "metadata" => kube_meta(name, labels),
        "spec" => Dict("type" => "ClusterIP", "selector" => labels,
                       "ports" => [Dict("name" => "hub", "port" => c.port, "targetPort" => "hub")]))
    secret = Dict("apiVersion" => "v1", "kind" => "Secret", "metadata" => kube_meta(name * "-secret", labels),
        "type" => "Opaque", "stringData" => Dict("KAIMONSLATE_HOSTED_SECRET" => slate_hub_secret(s, p)))
    job = Dict("apiVersion" => "batch/v1", "kind" => "Job", "metadata" => kube_meta(name * "-setup", setup),
        "spec" => Dict("backoffLimit" => 0, "ttlSecondsAfterFinished" => 3600,
                       "template" => Dict("metadata" => Dict("labels" => setup), "spec" => hub_pod_spec(s, p, :setup))))
    return (; deployment, service, secret, job)
end

# How long an environment's build may take, and how often it is asked after.
const KUBE_SETUP_SECONDS = Ref(3600.0)
const KUBE_POLL_SECONDS = Ref(2.0)

function run_hub_setup!(c::HubCluster, s::SlateConfig, project::AbstractString)
    t, hc = kube_target(c), s.containers
    job = hub_objects(s, project).job
    name = job["metadata"]["name"]
    # A Job's pod template cannot be changed, so one from before is taken away with its pods first.
    r = kube(t, "DELETE", kube_path(t, :job, name); query = "propagationPolicy=Foreground")
    r.status in (200, 202, 404) || error("Could not remove the hub's last environment build: " * kube_reason(r))
    began = time()
    while r.status != 404 && time() - began < 120
        sleep(KUBE_POLL_SECONDS[])
        r = kube(t, "GET", kube_path(t, :job, name))
    end
    kube_apply!(t, :job, job)
    while time() - began < KUBE_SETUP_SECONDS[]
        sleep(KUBE_POLL_SECONDS[])
        r = kube(t, "GET", kube_path(t, :job, name))
        r.status == 200 || continue
        st = get(r.body, "status", Dict())
        get(st, "succeeded", 0) >= 1 && return nothing
        get(st, "failed", 0) >= 1 &&
            error("Building the hub's environment failed: " * last(strip(hub_logs(c, hc, project; setup = true)), 500))
    end
    error("Building the hub's environment took more than $(round(Int, KUBE_SETUP_SECONDS[] / 60)) minutes")
end

# Applied every start: the Deployment is brought to the image and limits configured now, and to one pod.
function run_hub!(c::HubCluster, s::SlateConfig, project::AbstractString)
    t = kube_target(c)
    o = hub_objects(s, project)
    kube_apply!(t, :secret, o.secret)
    kube_apply!(t, :service, o.service)
    kube_apply!(t, :deployment, o.deployment)
    return nothing
end

function stop_hub!(c::HubCluster, hc::HubContainers, project::AbstractString)
    t = kube_target(c)
    r = kube(t, "PATCH", kube_path(t, :deployment, hub_container_name(hc, project)) * "/scale",
             Dict("spec" => Dict("replicas" => 0)); content_type = "application/merge-patch+json")
    return (; ok = r.status == 200, out = "", err = r.status == 200 ? "" : kube_reason(r))
end

function hub_logs(c::HubCluster, hc::HubContainers, project::AbstractString; setup::Bool = false)
    t = try kube_target(c) catch; return "" end
    sel = "app=" * hub_labels(hc, project; setup)["app"]
    r = kube(t, "GET", kube_path(t, :pod); query = "labelSelector=" * HTTP.escapeuri(sel))
    (r.status == 200 && r.body isa AbstractDict) || return ""
    pods = get(r.body, "items", Any[])
    isempty(pods) && return ""
    pod = last(sort(pods; by = q -> string(get(q["metadata"], "creationTimestamp", ""))))
    l = kube(t, "GET", kube_path(t, :pod, pod["metadata"]["name"]) * "/log"; query = "tailLines=30")
    return l.status == 200 ? string(l.body) : ""
end
