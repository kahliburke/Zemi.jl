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
    limits = ["--user", "$uid:$uid", "--read-only", "--tmpfs", "/tmp:rw,size=2g,mode=1777", "--cap-drop", "ALL",
              "--security-opt", "no-new-privileges", "--pids-limit", string(hc.pids),
              "--memory", hc.memory, "--memory-swap", hc.memory, "--cpus", string(hc.cpus)]
    env = ["-e", "JULIA_DEPOT_PATH=/depot", "-e", "JULIA_PROJECT=/env", "-e", "HOME=/home/slate",
           "-e", "KAIMONSLATE_HOME=/home/slate/.kaimonslate", "-e", "KAIMON_CACHE_DIR=/home/slate/.cache/kaimon"]
    mounts = ["-v", "$(hc.kaimon):/src/Kaimon:ro", "-v", "$(hc.slate):/src/KaimonSlate.jl:ro", "-v", "$HUB_SCRIPTS:/scripts:ro",
              "-v", "$box/env:/env", "-v", "$box/depot:/depot", "-v", "$box/home:/home/slate", "-v", "$box/notebooks:/notebooks"]
    task == :setup && return ["--rm", "--name", name * "-setup", limits..., env..., mounts...,
                              hc.image, "julia", "--startup-file=no", "/scripts/setup.jl"]
    host = slate_host(s, p)
    return ["-d", "--name", name, "--restart", "unless-stopped", "-p", "127.0.0.1:$port:$port", limits..., env..., mounts...,
            "--env-file", joinpath(box, "hub-secret.env"),
            "-e", "KAIMONSLATE_HOSTED_CHECK=https://$host/.zemi/check", "-e", "KAIMONSLATE_ALLOWED_HOSTS=$host",
            "-e", "HUB_PORT=$port", "-e", "HUB_PROJECT=$p", "-e", "KAIMONSLATE_JOIN_DIR=/notebooks/$p/rooms",
            hc.image, "julia", "--startup-file=no", "/scripts/hub.jl"]
end

# ── Each project's hub: its state here, and when it was last used ───────────────────────────────

const HUB_STATES = Dict{String,NamedTuple}()     # project → (; state, since, error); state is :starting, :preparing, :up, :stopped, :failed
const HUB_ACTIVE = Dict{String,Float64}()        # project → when someone last used its hub
const HUB_LOCK = ReentrantLock()

hub_state(project::AbstractString) = lock(() -> get(HUB_STATES, String(project), (; state = :unknown, since = 0.0, error = "")), HUB_LOCK)
_hub_state!(project, state; error = "") = lock(() -> (HUB_STATES[String(project)] = (; state, since = time(), error = String(error))), HUB_LOCK)

"Someone is using `project`'s hub now: a request to it passed the check, or a page of it is open."
hub_active!(project::AbstractString) = (lock(() -> (HUB_ACTIVE[String(project)] = time()), HUB_LOCK); nothing)

"What `project`'s hub says of its notebooks when it answers, else `nothing`."
hub_answer(s::SlateConfig, project::AbstractString) =
    (a = get(s.hubs, uppercase(String(project)), ""); isempty(a) ? nothing : HUB_ANSWERS[](a))

"The container's state as Docker has it: \"running\", \"exited\", …, or \"\" when there is none."
function container_status(hc::HubContainers, project::AbstractString)
    r = docker("inspect", "-f", "{{.State.Status}}", hub_container_name(hc, project))
    return r.ok ? strip(r.out) : ""
end

# The project's box, owned by the container's user, with the secret its hub shares with the knowledge base.
function prepare_box!(s::SlateConfig, project::AbstractString)
    hc, p = s.containers, uppercase(String(project))
    box = hub_box(hc, p)
    dirs = [joinpath(box, d) for d in ("env", "depot", "home", "notebooks")]
    foreach(mkpath, (dirs..., joinpath(box, "notebooks", p, "rooms")))
    if any(d -> stat(d).uid != hc.uid, dirs)
        r = docker("run", "--rm", "--user", "0", "-v", "$box:/box", hc.image, "chown", "-R", "$(hc.uid):$(hc.uid)",
                   "/box/env", "/box/depot", "/box/home", "/box/notebooks")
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
        box = prepare_box!(s, p)
        if !isfile(joinpath(box, "env", "Manifest.toml"))
            _hub_state!(p, :preparing)
            r = docker("run", hub_docker_args(s, p, :setup)...)
            r.ok || error("Building the hub's environment failed: " * last(r.err, 500))
            _hub_state!(p, :starting)
        end
        st = container_status(hc, p)
        r = st == "running" ? (; ok = true, out = "", err = "") :
            isempty(st) ? docker("run", hub_docker_args(s, p, :hub)...) : docker("start", hub_container_name(hc, p))
        r.ok || error("Starting the hub's container failed: " * last(r.err, 500))
        for _ in 1:300
            hub_answer(s, p) === nothing || (_hub_state!(p, :up); hub_active!(p); return)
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
        r = docker("stop", hub_container_name(hc, p))
        if r.ok
            _hub_state!(p, :stopped)
            push!(stopped, p)
            @info "Stopped an idle hosted hub" project = p
        else
            @warn "Could not stop an idle hosted hub" project = p error = first(r.err, 300)
        end
    end
    return stopped
end

"Stop idle hosted hubs every `seconds`, when the knowledge base runs them; the task."
follow_hub_containers(kb::KB; seconds::Real = 60) = Threads.@spawn while !STOPPING[]
    pause(seconds)
    STOPPING[] && break
    try
        stop_idle_hubs!(kb)
    catch e
        @warn "Checking the hosted hubs for idleness failed" exception = e
    end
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
    st = hub_state(p)
    return json_response(Dict("ready" => ready, "state" => ready ? "up" : String(st.state), "error" => st.error))
end

# The page a contributor sees while their project's hub starts: it asks until the hub is up, then
# goes on to where they were going.
function hosted_starting_page(project::AbstractString)
    p = String(project)                       # a project key: capitals and digits
    html = """<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Starting $(p)'s notebooks</title><style>body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;
        background:#0d1020;color:#e8eaf2;font:15px/1.5 -apple-system,"Helvetica Neue",sans-serif}
        div{max-width:440px;padding:26px 30px;border-radius:12px;background:#151a2b;border:1px solid #2c3454;text-align:center}
        h1{margin:0 0 8px;font-size:19px;font-weight:600}p{margin:0;color:#aab2cc}</style></head>
        <body><div><h1>Starting $(p)'s notebooks</h1><p id="s">The project's hub was asleep. It is starting, which takes a moment.</p></div>
        <script>
        const say = { preparing: "Setting up the project's hub for the first time. This takes a few minutes.",
                      starting: "The project's hub was asleep. It is starting, which takes a moment." };
        async function ask() {
          const r = await fetch('/hosted/ready?project=' + encodeURIComponent($(JSON.json(String(project)))), { cache: 'no-store' })
            .then(x => x.json()).catch(() => null);
          if (r && r.ready) { location.reload(); return; }
          if (r && r.state === 'failed') { document.getElementById('s').textContent = 'The hub did not start: ' + (r.error || 'no reason given'); return; }
          if (r && say[r.state]) document.getElementById('s').textContent = say[r.state];
          setTimeout(ask, 2000);
        }
        setTimeout(ask, 1500);
        </script></body></html>"""
    return HTTP.Response(200, ["Content-Type" => "text/html; charset=utf-8", "Cache-Control" => "no-store"], html)
end
