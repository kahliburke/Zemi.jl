# The hosted projects' hubs in containers the knowledge base runs itself (`[slate.hosted.containers]`,
# see `HubContainers`). A project's container starts when one of its members comes to its notebooks,
# and stops once no one has had a page of it open, and nothing has run in it, for `idle_minutes`.
#
# Each container sees only its own project's box (`<boxes>/<project>`: the environment, package depot,
# home and notebooks), the Kaimon and Slate sources and the hub's scripts read-only, and nothing else
# of this machine. It runs as an unprivileged user with a read-only root, no capabilities and capped
# memory, CPUs and processes, and publishes its port on 127.0.0.1 alone, for the web server in front.

"The hub's scripts, mounted into its container at /scripts."
const HUB_SCRIPTS = joinpath(@__DIR__, "hosted")

"The Docker command, run with its arguments: `(; ok, out, err)`."
function _docker_cli(args::Vector{String})
    out, err = IOBuffer(), IOBuffer()
    ok = try
        success(pipeline(ignorestatus(`docker $args`); stdout = out, stderr = err))
    catch e
        print(err, sprint(showerror, e)); false
    end
    return (; ok, out = String(take!(out)), err = String(take!(err)))
end
"How the knowledge base runs Docker; replaced in tests."
const DOCKER = Ref{Function}(_docker_cli)
docker(args...) = DOCKER[](String[string(a) for a in args])

"The hubs run by Docker on this machine."
struct DockerHubs end

"How `hc`'s hubs are run: by Docker on this machine, or as pods in a cluster ([`HubCluster`](@ref), see hosted_kube.jl)."
hub_runtime(hc::HubContainers) = hc.cluster === nothing ? DockerHubs() : hc.cluster

"The user a hub runs as. In a cluster, the knowledge base's own: a pod may not take files over, and the boxes are its."
hub_uid(hc::HubContainers) = hc.cluster === nothing ? hc.uid : Int(_my_uid())

"What the hub at `address` says of its notebooks, or `nothing` when it does not answer."
function _hub_answers_http(address::AbstractString)
    r = try
        HTTP.get(address * "/api/hosted/notebooks"; request_timeout = 3, connect_timeout = 2, retry = false, status_exception = false)
    catch
        nothing
    end
    (r === nothing || r.status != 200) && return nothing
    return try JSON.parse(String(r.body)) catch; Dict{String,Any}() end
end
"How the knowledge base asks a hub about its notebooks; replaced in tests."
const HUB_ANSWERS = Ref{Function}(_hub_answers_http)

"The Dockerfile of the knowledge base's own hub image, run when `[slate.hosted.containers]` names no `image`."
const HUB_DOCKERFILE = joinpath(HUB_SCRIPTS, "Dockerfile")

"""
    hub_image(hc) -> String

The image `hc`'s containers run: the one it names, else the knowledge base's own, tagged by its
Dockerfile's contents, so a changed Dockerfile is built anew and the containers are made from it.
"""
hub_image(hc::HubContainers) =
    isempty(hc.image) ? "zemi-slate-hub:" * bytes2hex(sha256(read(HUB_DOCKERFILE)))[1:12] : hc.image

"Whether `hc`'s image is yet to be built: it is the knowledge base's own, and Docker does not have it."
hub_image_missing(hc::HubContainers) = isempty(hc.image) && !docker("image", "inspect", hub_image(hc)).ok

const HUB_IMAGE_LOCK = ReentrantLock()

"Build the knowledge base's own hub image if it is the one run and is not built yet; its tag."
function hub_image!(hc::HubContainers)
    lock(HUB_IMAGE_LOCK) do
        if hub_image_missing(hc)
            r = docker("build", "-t", hub_image(hc), "-f", HUB_DOCKERFILE, HUB_SCRIPTS)
            r.ok || error("Building the hub's image failed: " * last(r.err, 500))
        end
    end
    return hub_image(hc)
end

hub_container_name(hc::HubContainers, project::AbstractString) = replace(hc.name, "{project}" => lowercase(String(project)))
hub_box(hc::HubContainers, project::AbstractString) = joinpath(hc.boxes, lowercase(String(project)))

"""
    hub_docker_args(s, project, task) -> Vector{String}

The arguments to `docker run` for `project`'s container: `task` is `:hub`, the hub itself, detached
and restarted with the machine, or `:setup`, building its environment once.
"""
function hub_docker_args(s::SlateConfig, project::AbstractString, task::Symbol)
    hc, p = s.containers, uppercase(String(project))
    box, port, name, uid = hub_box(hc, p), hub_port(s, p), hub_container_name(hc, p), hc.uid
    size = hub_size(hc, p)
    limits = ["--user", "$uid:$uid", "--read-only", "--tmpfs", "/tmp:rw,size=2g,mode=1777", "--cap-drop", "ALL",
              "--security-opt", "no-new-privileges", "--pids-limit", string(hc.pids),
              "--memory", size.memory, "--memory-swap", size.memory]
    size.cpus > 0 && append!(limits, ["--cpus", string(size.cpus)])
    env = ["-e", "JULIA_DEPOT_PATH=/depot", "-e", "JULIA_PROJECT=/env", "-e", "HOME=/home/slate",
           "-e", "KAIMONSLATE_HOME=/home/slate/.kaimonslate", "-e", "KAIMON_CACHE_DIR=/home/slate/.cache/kaimon"]
    mounts = ["-v", "$(hc.kaimon):/src/Kaimon:ro", "-v", "$(hc.slate):/src/KaimonSlate.jl:ro", "-v", "$HUB_SCRIPTS:/scripts:ro",
              "-v", "$box/env:/env", "-v", "$box/depot:/depot", "-v", "$box/home:/home/slate", "-v", "$box/notebooks:/notebooks"]
    task == :setup && return ["--rm", "--name", name * "-setup", limits..., env..., mounts...,
                              hub_image(hc), "julia", "--startup-file=no", "/scripts/setup.jl"]
    host = slate_host(s, p)
    return ["-d", "--name", name, "--restart", "unless-stopped", "-p", "127.0.0.1:$port:$port", limits..., env..., mounts...,
            "--env-file", joinpath(box, "hub-secret.env"),
            "-e", "KAIMONSLATE_HOSTED_CHECK=https://$host/.zemi/check", "-e", "KAIMONSLATE_ALLOWED_HOSTS=$host",
            "-e", "HUB_PORT=$port", "-e", "HUB_PROJECT=$p", "-e", "KAIMONSLATE_JOIN_DIR=/notebooks/$p/rooms",
            hub_image(hc), "julia", "--startup-file=no", "/scripts/hub.jl"]
end

# ── Each project's hub: its state here, and when it was last used ───────────────────────────────

const HUB_STATES = Dict{String,NamedTuple}()     # project → (; state, since, error); state is :starting, :preparing, :up, :stopped, :failed
const HUB_ACTIVE = Dict{String,Float64}()        # project → when someone last used its hub
const HUB_LOCK = ReentrantLock()

# Where a start has got to: `:image` (building the hub's image, when it is not built), `:folder`,
# `:environment` (building it, the first time only), `:container`,
# then `:loading` (the hub loading in its container), and when the start began.
const HUB_STEPS = Dict{String,NamedTuple}()     # project → (; step, began)
_hub_step!(project, step; start = false) = lock(() -> (HUB_STEPS[String(project)] = (; step, began = start ? time() :
                                         get(HUB_STEPS, String(project), (; began = time())).began)), HUB_LOCK)
hub_step(project::AbstractString) = lock(() -> get(HUB_STEPS, String(project), (; step = :folder, began = time())), HUB_LOCK)

"""
    hub_log_line(hc, project, step) -> String

The latest line the container working on `project`'s start wrote, for the page waiting on it: the
setup container's while the environment is built, else the hub's. `""` without one.
"""
function hub_log_line(hc::HubContainers, project::AbstractString, step::Symbol)
    step in (:environment, :container, :loading) || return ""
    out = hub_logs(hub_runtime(hc), hc, project; setup = step === :environment)
    lines = split(replace(out, r"\e\[[0-9;?]*[A-Za-z]" => ""), r"[\r\n]+")
    for l in Iterators.reverse(lines)
        t = strip(l)
        (isempty(t) || startswith(t, "└") || startswith(t, "│")) && continue
        return first(String(t), 160)
    end
    return ""
end

hub_state(project::AbstractString) = lock(() -> get(HUB_STATES, String(project), (; state = :unknown, since = 0.0, error = "")), HUB_LOCK)
_hub_state!(project, state; error = "") = lock(() -> (HUB_STATES[String(project)] = (; state, since = time(), error = String(error))), HUB_LOCK)

"Someone is using `project`'s hub now: a request to it passed the check, or a page of it is open."
hub_active!(project::AbstractString) = (lock(() -> (HUB_ACTIVE[String(project)] = time()), HUB_LOCK); nothing)

"What `project`'s hub says of its notebooks when it answers, else `nothing`."
hub_answer(s::SlateConfig, project::AbstractString) =
    (a = get(s.hubs, uppercase(String(project)), ""); isempty(a) ? nothing : HUB_ANSWERS[](a))

const HUB_UP = Dict{String,Tuple{Float64,Bool}}()   # project → (when asked, whether its hub answered)

"""
    hub_up(s, project; within = 5) -> Bool

Whether `project`'s hub answers, as last asked no more than `within` seconds ago. The check before
every request to a hub asks it, so the answer is kept a moment rather than asked each time.
"""
function hub_up(s::SlateConfig, project::AbstractString; within::Real = 5)
    p = uppercase(String(project))
    seen = lock(() -> get(HUB_UP, p, nothing), HUB_LOCK)
    seen !== nothing && time() - seen[1] < within && return seen[2]
    up = hub_answer(s, p) !== nothing
    lock(() -> (HUB_UP[p] = (time(), up)), HUB_LOCK)
    return up
end

"""
    container_status(hc, project) -> (; status, image)

The container's state as Docker has it, `\"running\"`, `\"exited\"`, …, or `\"\"` when there is none,
and the image it was made from.
"""
function container_status(hc::HubContainers, project::AbstractString)
    r = docker("inspect", "-f", "{{.State.Status}} {{.Config.Image}}", hub_container_name(hc, project))
    r.ok || return (; status = "", image = "")
    w = split(strip(r.out))
    return (; status = String(get(w, 1, "")), image = String(get(w, 2, "")))
end

"Build `project`'s environment in its box, once, waiting for it; an error when that fails."
function run_hub_setup!(::DockerHubs, s::SlateConfig, project::AbstractString)
    r = docker("run", hub_docker_args(s, project, :setup)...)
    r.ok || error("Building the hub's environment failed: " * last(r.err, 500))
    return nothing
end

"Have `project`'s hub running, from the image run now; an error when it cannot be started."
function run_hub!(::DockerHubs, s::SlateConfig, project::AbstractString)
    hc = s.containers
    st = container_status(hc, project)
    # A container made from another image than the one run now is made again.
    if !isempty(st.status) && st.image != hub_image(hc)
        docker("rm", "-f", hub_container_name(hc, project))
        st = (; status = "", image = "")
    end
    r = st.status == "running" ? (; ok = true, out = "", err = "") :
        isempty(st.status) ? docker("run", hub_docker_args(s, project, :hub)...) : docker("start", hub_container_name(hc, project))
    r.ok || error("Starting the hub's container failed: " * last(r.err, 500))
    return nothing
end

"Stop `project`'s hub: `(; ok, err)`."
stop_hub!(::DockerHubs, hc::HubContainers, project::AbstractString) = docker("stop", hub_container_name(hc, project))

"The latest lines `project`'s hub wrote, or its environment's build with `setup`; `\"\"` without any."
function hub_logs(::DockerHubs, hc::HubContainers, project::AbstractString; setup::Bool = false)
    r = docker("logs", "--tail", "30", hub_container_name(hc, project) * (setup ? "-setup" : ""))
    return r.ok ? r.out * "\n" * r.err : ""
end

# The project's box, owned by the container's user, with the secret its hub shares with the knowledge base.
# A new notebooks folder starts from the notebooks the knowledge base keeps (`content`, see notebook_store.jl).
function prepare_box!(s::SlateConfig, project::AbstractString; content::Union{Config,Nothing} = nothing)
    hc, p = s.containers, uppercase(String(project))
    box = hub_box(hc, p)
    dirs = [joinpath(box, d) for d in ("env", "depot", "home", "notebooks")]
    fresh = !isdir(box_notebooks(hc, p))
    foreach(mkpath, (dirs..., joinpath(box, "notebooks", p, "rooms")))
    fresh && content !== nothing && fill_box!(content, p, box_notebooks(hc, p))
    # Given to the container's user, and left readable by the knowledge base, which reads the notebooks:
    # a service's umask (UMask=0077) makes its folders private. Under rootless Docker the container's
    # user is another uid here than `uid`, so a folder is given once it is no longer the knowledge base's.
    me = _my_uid()
    readable(d) = try readdir(d); true catch; false end
    uid = hub_uid(hc)
    if any(d -> (stat(d).uid == me && me != uid) || !readable(d), dirs)
        given = "/box/env /box/depot /box/home /box/notebooks"
        r = docker("run", "--rm", "--user", "0", "-v", "$box:/box", hub_image!(hc), "sh", "-c",
                   "chown -R $uid:$uid $given && chmod -R u+rwX,go+rX $given")
        r.ok || error("Could not give the box to the container's user: " * first(r.err, 300))
    end
    f = joinpath(box, "hub-secret.env")
    write(f, "KAIMONSLATE_HOSTED_SECRET=" * slate_hub_secret(s, p) * "\n")
    chmod(f, 0o600)
    return box
end

"""
    start_hub!(kb, project) -> Task or nothing

Start `project`'s hub container in the background if it is not up: its box is made ready, its
environment built the first time (`:preparing`), and the container started or made. `hub_state`
follows it. Nothing happens while a start is under way.
"""
function start_hub!(kb::KB, project::AbstractString)
    s = hosted_slate(kb)
    (s === nothing || s.containers === nothing) && return nothing
    p = uppercase(String(project))
    p in s.projects || return nothing
    go = lock(HUB_LOCK) do
        get(HUB_STATES, p, (; state = :unknown)).state in (:starting, :preparing) && return false
        HUB_STATES[p] = (; state = :starting, since = time(), error = "")
        HUB_ACTIVE[p] = time()
        true
    end
    go || return nothing
    return Threads.@spawn try
        hc = s.containers
        build = hub_image_missing(hc)
        _hub_step!(p, build ? :image : :folder; start = true)
        if build
            _hub_state!(p, :preparing)
            hub_image!(hc)
            _hub_state!(p, :starting)
        end
        _hub_step!(p, :folder)
        box = prepare_box!(s, p; content = kb.config)
        if !isfile(joinpath(box, "env", "Manifest.toml"))
            _hub_state!(p, :preparing)
            _hub_step!(p, :environment)
            run_hub_setup!(hub_runtime(hc), s, p)
            _hub_state!(p, :starting)
        end
        _hub_step!(p, :container)
        run_hub!(hub_runtime(hc), s, p)
        _hub_step!(p, :loading)
        for _ in 1:300
            if hub_answer(s, p) !== nothing
                _hub_state!(p, :up)
                hub_active!(p)
                lock(() -> delete!(HUB_UP, p), HUB_LOCK)
                refresh_hub_tools!(kb, p)
                return
            end
            sleep(1)
        end
        error("The hub's container started, but the hub did not answer")
    catch e
        msg = e isa ErrorException ? e.msg : sprint(showerror, e)
        @warn "A hosted hub did not start" project = p error = msg
        _hub_state!(p, :failed; error = msg)
    end
end

"""
    stop_idle_hubs!(kb; now = time()) -> Vector{String}

Stop the containers of hosted projects whose hubs no one has used for `idle_minutes`: no page of
theirs open and nothing running in them. Returns the projects stopped.
"""
function stop_idle_hubs!(kb::KB; now::Real = time())
    s = hosted_slate(kb)
    (s === nothing || s.containers === nothing) && return String[]
    hc, stopped = s.containers, String[]
    for p in s.projects
        a = hub_answer(s, p)
        a === nothing && continue
        open = any(n -> !isempty(get(n, "people", Any[])), get(a, "notebooks", Any[])) || get(a, "busy", false) === true
        open && (hub_active!(p); continue)
        last = lock(() -> get!(HUB_ACTIVE, p, now), HUB_LOCK)
        now - last < 60hc.idle_minutes && continue
        r = stop_hub!(hub_runtime(hc), hc, p)
        if r.ok
            try
                take_revisions!(kb, p; now, final = true)
            catch e
                @warn "Taking a stopped hub's notebook revisions failed" project = p exception = e
            end
            _hub_state!(p, :stopped)
            lock(() -> delete!(HUB_UP, p), HUB_LOCK)
            push!(stopped, p)
            @info "Stopped an idle hosted hub" project = p
        else
            @warn "Could not stop an idle hosted hub" project = p error = first(r.err, 300)
        end
    end
    return stopped
end

"Take the hosted projects' notebook revisions (notebook_store.jl), stop idle hubs, and read the running hubs' tools (hub_tools.jl) every `seconds`, when the knowledge base runs them; the task."
follow_hub_containers(kb::KB; seconds::Real = 60) = Threads.@spawn while !STOPPING[]
    pause(seconds)
    STOPPING[] && break
    try
        take_all_revisions!(kb)
        stop_idle_hubs!(kb)
        refresh_running_hub_tools!(kb)
    catch e
        @warn "Checking the hosted hubs for idleness failed" exception = e
    end
end

"""
    wake_room_hub!(kb, caller, project, document) -> Bool

Start `project`'s hosted hub when `caller` joins `document`'s room from a hub of their own and the
room's notebook is one the hosted hub keeps: the room holds no copy of it, so while that hub is down
there is no one to fill theirs. Whether a start is under way.
"""
function wake_room_hub!(kb::KB, caller::Caller, project::AbstractString, document::AbstractString)
    caller.via == :hosted_hub && return false
    s = hosted_slate(kb)
    p = uppercase(strip(String(project)))
    (s === nothing || s.containers === nothing || !(p in s.projects)) && return false
    r = query(kb, "SELECT hub FROM room_notebooks WHERE room = ?", (collab_room(p, document),))
    (isempty(r) || only(r).hub != "hosted") && return false
    hub_up(s, p) && return false
    start_hub!(kb, p)
    return hub_state(p).state in (:starting, :preparing)
end

"""
    hosted_ready_response(kb, req, params) -> HTTP.Response

`/hosted/ready?project=P`, for a contributor waiting on `P`'s hub to start: `{ready, state, error}`.
"""
function hosted_ready_response(kb::KB, req::HTTP.Request, params)
    s = hosted_slate(kb)
    p = uppercase(get(params, "project", ""))
    (s === nothing || !(p in s.projects)) && return HTTP.Response(404)
    caller = shared_caller(kb, req)
    (caller.via != :anonymous && project_access(kb, caller, p) >= CONTRIBUTE) || return json_response(Dict("error" => "Not a contributor"); status = 403)
    ready = hub_answer(s, p) !== nothing
    st = hub_state(p)
    ready || st.state in (:starting, :preparing, :failed) || start_hub!(kb, p)
    st, step = hub_state(p), hub_step(p)
    return json_response(Dict("ready" => ready, "state" => ready ? "up" : String(st.state), "error" => st.error,
                              "step" => String(step.step), "elapsed" => round(Int, time() - step.began),
                              "log" => ready ? "" : hub_log_line(s.containers, p, step.step)))
end

# The page a contributor sees while their project's hub starts: the steps of the start, each ticked as
# it is done, the time it has taken, and the latest line the container wrote. It asks every two
# seconds, and goes on to where the person was going once the hub is up.
function hosted_starting_page(project::AbstractString)
    p = String(project)                       # a project key: capitals and digits
    html = """<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Starting $(p)'s notebooks</title><style>
        body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:#0d1020;color:#e8eaf2;
             font:15px/1.5 -apple-system,"Helvetica Neue",sans-serif}
        .card{width:min(480px,90vw);padding:26px 30px;border-radius:12px;background:#151a2b;border:1px solid #2c3454}
        h1{margin:0 0 4px;font-size:19px;font-weight:600}.sub{margin:0 0 18px;color:#aab2cc;font-size:14px}
        ol{list-style:none;margin:0 0 16px;padding:0}li{display:flex;align-items:center;gap:10px;padding:5px 0;color:#6f7896}
        li.now{color:#e8eaf2}li.done{color:#aab2cc}li.skip{display:none}
        .m{width:16px;height:16px;flex:none;display:inline-flex;align-items:center;justify-content:center;font-size:12px}
        li.done .m::before{content:"✓";color:#3fb950}li.todo .m::before{content:"○"}
        li.now .m{border:2px solid #2f6fd0;border-top-color:transparent;border-radius:50%;animation:spin .8s linear infinite;box-sizing:border-box}
        @keyframes spin{to{transform:rotate(360deg)}}
        .t{margin-left:auto;font-variant-numeric:tabular-nums;color:#6f7896;font-size:13px}
        .log{min-height:1.4em;margin:0;padding:8px 10px;border-radius:7px;background:#0d1020;color:#8f98b8;
             font:12px/1.4 ui-monospace,Menlo,monospace;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
        .err{color:#f0a8a8}</style></head>
        <body><div class="card"><h1>Starting $(p)'s notebooks</h1>
        <p class="sub" id="sub">The project's hub was asleep. Starting it usually takes about a minute.</p>
        <ol id="steps">
          <li data-s="image"><span class="m"></span>Building the hubs' container image (once: a few minutes)</li>
          <li data-s="folder"><span class="m"></span>Getting the project's folder ready</li>
          <li data-s="environment"><span class="m"></span>Building its Julia environment (the first time only: a few minutes)</li>
          <li data-s="container"><span class="m"></span>Starting its container</li>
          <li data-s="loading"><span class="m"></span>Loading Slate and the project's notebooks<span class="t" id="t"></span></li>
        </ol>
        <p class="log" id="log" title="The latest line the container wrote"></p></div>
        <script>
        const order = ['image', 'folder', 'environment', 'container', 'loading'];
        const once = ['image', 'environment'], seen = new Set();
        let elapsed = 0;
        const clock = s => Math.floor(s / 60) + ':' + String(s % 60).padStart(2, '0');
        setInterval(() => { elapsed++; document.getElementById('t').textContent = clock(elapsed); }, 1000);
        function show(r) {
          seen.add(r.step);
          const at = order.indexOf(r.step);
          document.querySelectorAll('#steps li').forEach(li => {
            const i = order.indexOf(li.dataset.s);
            li.className = once.includes(li.dataset.s) && !seen.has(li.dataset.s) && at > i ? 'skip' : i < at ? 'done' : i === at ? 'now' : 'todo';
          });
          if (typeof r.elapsed === 'number' && Math.abs(r.elapsed - elapsed) > 2) elapsed = r.elapsed;
          document.getElementById('log').textContent = r.log || '';
        }
        async function ask() {
          const r = await fetch('/hosted/ready?project=' + encodeURIComponent($(JSON.json(p))), { cache: 'no-store' })
            .then(x => x.json()).catch(() => null);
          if (r && r.ready) { document.querySelectorAll('#steps li').forEach(li => li.className = li.className === 'skip' ? 'skip' : 'done'); location.reload(); return; }
          if (r && r.state === 'failed') {
            const s = document.getElementById('sub'); s.textContent = 'The hub did not start: ' + (r.error || 'no reason given'); s.className = 'sub err';
            document.querySelectorAll('#steps li.now').forEach(li => li.className = 'todo'); return;
          }
          if (r) show(r);
          setTimeout(ask, 2000);
        }
        ask();
        </script></body></html>"""
    return HTTP.Response(200, ["Content-Type" => "text/html; charset=utf-8", "Cache-Control" => "no-store"], html)
end
