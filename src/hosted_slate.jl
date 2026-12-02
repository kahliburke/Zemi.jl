# Slate hubs the knowledge base hosts (ZEMI-330): each hosted project's notebooks, kept and run on the
# server in a container of the project's own, opened in the browser by the project's members at a host
# of the hub's own (`[slate.hosted] host`, `{project}.slate.<base host>`). Caddy serves those hosts:
# `/.zemi/*` it sends here, and every other request it first asks `/.zemi/check` about
# (`forward_auth`), passing it on to the project's hub with who is asking.
#
# A hub runs the members' code, so it is never given the knowledge base's own session cookie. A person
# is sent to the knowledge base, where they are signed in, which hands back a one-time code; the code
# becomes a cookie for the hub's host that is good for that hub and nothing else. Each hub shares a
# secret of its own with the knowledge base (`slate_hub_secret`), so one project's hub cannot act as
# another's. Sessions are kept in memory: after a restart people are sent through again.

const HOSTED_COOKIE = "zemi_hosted"
const HOSTED_CODES = Dict{String,NamedTuple}()      # one-time code → (; user_id, project, expires)
const HOSTED_SESSIONS = Dict{String,NamedTuple}()   # secret hash → (; user_id, project, expires)
"Sessions dropped because their person lost access, until they would have expired: secret hash → expiry."
const HOSTED_REVOKED = Dict{String,Float64}()
const HOSTED_LOCK = ReentrantLock()
const HOSTED_SESSION_HOURS = 12
"Each hosted hub's CURVE public key, by project, as it gave it with its last ticket: vouched for in its project's rooms."
const HOSTED_HUB_KEYS = Dict{String,String}()

"The `[slate]` configuration when the knowledge base hosts hubs, else `nothing`."
hosted_slate(kb::KB) = (s = kb.config.slate; slate_hosted(s) ? s : nothing)

"What of the hosted projects' `req` is for (see [`slate_site_at`](@ref)): a hub, an app, or `nothing`."
function hosted_site(kb::KB, req::HTTP.Request)
    s = hosted_slate(kb)
    s === nothing && return nothing
    return slate_site_at(s, HTTP.header(req, "Host", ""))
end

"The hosted project whose hub's or app's host `req` is for, or `nothing`."
hosted_project(kb::KB, req::HTTP.Request) = (site = hosted_site(kb, req); site === nothing ? nothing : site.project)

"Whether `project`'s notebooks are hosted."
hosted_for(kb::KB, project::AbstractString) = (s = hosted_slate(kb); s !== nothing && uppercase(strip(project)) in s.projects)

"""
    hosted_server(project) -> Caller

Who `project`'s hosted hub is in its rooms: the project's server, which runs code for its contributors.
Its scope is that project alone. Admitted while the project is hosted (see [`collab_reaches`](@ref)).
"""
hosted_server(project::AbstractString) =
    Caller(nothing, "$(uppercase(project)) server", "", Set{String}(), :hosted_hub, nothing, Set([uppercase(String(project))]))

"Whether `req` carries the secret `project`'s hosted hub shares with the knowledge base."
function hosted_hub_secret(kb::KB, req::HTTP.Request, project::AbstractString)
    secret = slate_hub_secret(kb.config.slate, project)
    given = HTTP.header(req, "X-Zemi-Hub-Secret", "")
    return !isempty(secret) && secret_hash(given) == secret_hash(secret)
end

"The person `req`'s hub cookie names, for hosted project `project`'s hub."
function hosted_caller(kb::KB, req::HTTP.Request, project::AbstractString)
    secret = cookie(req, HOSTED_COOKIE)
    isempty(secret) && return ANONYMOUS
    s = lock(() -> get(HOSTED_SESSIONS, secret_hash(secret), nothing), HOSTED_LOCK)
    (s === nothing || s.expires < time() || s.project != project) && return ANONYMOUS
    ismissing(scalar(kb, "SELECT id FROM users WHERE id = ?", (s.user_id,))) && return ANONYMOUS
    return account_caller(kb, s.user_id, :session)
end

"""
    hosted_recheck!(kb) -> Set{Tuple{Int,String}}

Drop the hosted hubs' sessions and codes of people who no longer contribute to their projects.
Returns `(user id, project)` for each of them (see [`collab_recheck!`](@ref)).
"""
function hosted_recheck!(kb::KB)
    ended = Set{Tuple{Int,String}}()
    hosted_slate(kb) === nothing && return ended
    held = lock(HOSTED_LOCK) do
        Set{Tuple{Int,String}}((s.user_id, s.project) for d in (HOSTED_SESSIONS, HOSTED_CODES) for s in values(d))
    end
    for (uid, project) in held
        who = ismissing(scalar(kb, "SELECT id FROM users WHERE id = ?", (uid,))) ? ANONYMOUS : account_caller(kb, uid, :session)
        (hosted_for(kb, project) && project_access(kb, who, project) >= CONTRIBUTE) || push!(ended, (uid, project))
    end
    lock(HOSTED_LOCK) do
        for (h, s) in HOSTED_SESSIONS
            (s.user_id, s.project) in ended && (HOSTED_REVOKED[h] = s.expires)
        end
        filter!(((_, e),) -> e >= time(), HOSTED_REVOKED)
        filter!(((_, s),) -> !((s.user_id, s.project) in ended) && s.expires >= time(), HOSTED_SESSIONS)
        filter!(((_, c),) -> !((c.user_id, c.project) in ended) && c.expires >= time(), HOSTED_CODES)
    end
    return ended
end

"""
    hosted_access_ended(kb, ended)

Tell each hosted hub to close the page sockets of the people in `ended` (`(user id, project)`) whose
access to its project ended, in the background. A hub is reached at its address on this machine
(`[slate.hosted] hubs`), with its own secret; one without an address is not told.
"""
function hosted_access_ended(kb::KB, ended)
    s = hosted_slate(kb)
    s === nothing && return nothing
    for project in unique(last.(collect(ended)))
        users = JSON.json(Dict("users" => sort!([string(uid) for (uid, p) in ended if p == project])))
        # The hub, and each of the project's apps, each with its own secret.
        told = [(get(s.hubs, project, ""), "/api/collab/access-ended", slate_hub_secret(s, project), "")]
        for (app, addr) in get(s.apps, project, Dict{String,String}())
            push!(told, (addr, "/api/access-ended", slate_app_secret(s, project, app), app))
        end
        for (addr, path, secret, app) in told
            (isempty(addr) || isempty(secret)) && continue
            Threads.@spawn try
                HTTP.post(addr * path, ["Content-Type" => "application/json", "X-Zemi-Hub-Secret" => secret], users;
                          request_timeout = 10, retry = false)
            catch e
                @warn "Could not tell a hosted $(isempty(app) ? "hub" : "app") whose access ended" project app exception = e
            end
        end
    end
    return nothing
end

"""
    hosted_project_notebooks(kb, project) -> NamedTuple

The notebooks `project`'s hosted hub keeps, as its front page lists them, for the project's page:
`(; hosted, asleep, notebooks, new, error)`, each notebook `(; name, title, changed, people, open, document)`,
`open` the address that signs its viewer in at the hub and opens it there, `document` its document id
(its room's name; `""` where it has none or its file is not this machine's), and `new` where a new one
is made. The hub is asked at its address on this machine (`[slate.hosted] hubs`). A hub the knowledge
base runs may be `asleep`, its container stopped: its notebooks are then read from its box, and
opening one starts it.
"""
function hosted_project_notebooks(kb::KB, project::AbstractString)
    s, p = hosted_slate(kb), uppercase(strip(project))
    (s === nothing || !(p in s.projects)) && return (; hosted = false, asleep = false, notebooks = Any[], new = "", error = "")
    enter(path) = kb.config.shared.base_url * "/hosted/enter?to=" * HTTP.escapeuri("https://$(slate_host(s, p))$path")
    # Its document id, the name of its room, from its file in the box where the knowledge base runs the hub.
    docid(n) = s.containers === nothing ? "" : _notebook_docid(joinpath(hub_box(s.containers, p), "notebooks", p, String(n)))
    entry(n, title, changed, people) = (; name = String(n), title = String(title), changed = Float64(changed), people = String.(people),
                                         open = enter("/hosted/open?name=" * HTTP.escapeuri(String(n))), document = docid(n))
    isempty(get(s.hubs, p, "")) &&
        return (; hosted = true, asleep = false, notebooks = Any[], new = enter("/#new"), error = "Its hub's address on this machine is not configured")
    a = hub_answer(s, p)
    if a === nothing
        s.containers === nothing &&
            return (; hosted = true, asleep = false, notebooks = Any[], new = enter("/#new"), error = "Its hub did not answer")
        dir = joinpath(hub_box(s.containers, p), "notebooks", p)
        files = box_notebook_files(dir)
        nbs = sort!([entry(f, _notebook_heading(joinpath(dir, f)), mtime(joinpath(dir, f)), String[]) for f in files]; by = n -> -n.changed)
        return (; hosted = true, asleep = true, notebooks = nbs, new = enter("/#new"), error = "")
    end
    nbs = [entry(n["name"], get(n, "title", ""), get(n, "changed", 0), get(n, "people", String[]))
           for n in get(a, "notebooks", Any[]) if n isa AbstractDict && haskey(n, "name")]
    return (; hosted = true, asleep = false, notebooks = nbs, new = enter("/#new"), error = "")
end

"""
    box_notebook_files(dir) -> Vector{String}

The notebooks in a hosted project's folder `dir`, as its hub lists them: its `.jl` files, and the
notebook of each folder a standalone notebook was unpacked into (`<folder>/…/<file>.jl`, named in
the folder's `.slatebundle.json`, else its first `.jl` file).
"""
function box_notebook_files(dir::AbstractString)
    out = String[]
    isdir(dir) || return out
    for f in readdir(dir)
        startswith(f, ".") && continue
        p = joinpath(dir, f)
        if endswith(f, ".jl") && isfile(p)
            push!(out, f)
        elseif isdir(p) && !islink(p) && isfile(joinpath(p, ".slatebundle.json"))
            nb = try String(get(JSON.parsefile(joinpath(p, ".slatebundle.json")), "notebook", "")) catch; "" end
            if isempty(nb)
                i = findfirst(g -> endswith(g, ".jl") && isfile(joinpath(p, g)), readdir(p))
                nb = i === nothing ? "" : readdir(p)[i]
            end
            q = normpath(joinpath(p, nb))
            (!isempty(nb) && startswith(q, p * "/") && isfile(q)) && push!(out, f * "/" * join(splitpath(relpath(q, p)), "/"))
        end
    end
    return out
end

# A Slate notebook's document id, from its settings footer (`#   docid = …`); "" without one or a file to read.
function _notebook_docid(path::AbstractString)
    isfile(path) || return ""
    for line in eachline(path)
        m = match(r"^#\s+docid\s*=\s*([A-Za-z0-9][A-Za-z0-9._:-]*)\s*$", line)
        m === nothing || return String(m.captures[1])
    end
    return ""
end

# A notebook file's first Markdown heading, its title as the hub would show it; "" without one.
function _notebook_heading(path::AbstractString)
    for line in eachline(path)
        m = match(r"^#\s+(\S.*)$", line)
        m === nothing || return strip(m.captures[1])
    end
    return ""
end

"""
    hosted_tls_response(kb, params) -> HTTP.Response

`/.zemi/tls?domain=<host>`, the web server's question before it gets a certificate for a host on demand:
200 for a hosted project's hub host, 404 for anything else.
"""
hosted_tls_response(kb::KB, params) =
    (s = hosted_slate(kb); s !== nothing && slate_project_at(s, get(params, "domain", "")) !== nothing) ?
        HTTP.Response(200) : HTTP.Response(404)

"""
    hosted_enter_response(kb, req, params) -> HTTP.Response

`/hosted/enter?to=<address on a hub's or an app's host>`, on the knowledge base's own host: for a
contributor to the hosted project whose hub or app that is, signed in here, a one-time code, and on to
that host to redeem it.
"""
function hosted_enter_response(kb::KB, req::HTTP.Request, params)
    s = hosted_slate(kb)
    s === nothing && return HTTP.Response(404)
    caller = shared_caller(kb, req)
    caller.via == :anonymous && return redirect("/auth/sign-in?return_to=" * HTTP.escapeuri(req.target))
    to = get(params, "to", "")
    m = match(r"^https://([^/]+)(/.*)?$", to)
    site = m === nothing ? nothing : slate_site_at(s, m.captures[1])
    site === nothing && return HTTP.Response(404, ["Content-Type" => "text/plain; charset=utf-8"], "No hosted notebooks there.")
    project = site.project
    path = something(m.captures[2], "/")
    startswith(path, "//") && (path = "/")
    project_access(kb, caller, project) >= CONTRIBUTE ||
        return HTTP.Response(403, ["Content-Type" => "text/plain; charset=utf-8"], "These notebooks are $(project)'s: you are not one of its contributors.")
    # A hub the knowledge base runs, asleep: it is started, and the person waits here until it answers.
    # An app is not the knowledge base's to start.
    if isempty(site.app) && s.containers !== nothing && hub_answer(s, project) === nothing
        start_hub!(kb, project)
        return hosted_starting_page(project)
    end
    code = bytes2hex(rand(SECRET_RNG, UInt8, 24))
    lock(HOSTED_LOCK) do
        filter!(((_, c),) -> c.expires > time(), HOSTED_CODES)
        HOSTED_CODES[code] = (; user_id = caller.user_id, project, expires = time() + 60)
    end
    return redirect("https://$(site.host)/.zemi/enter?code=$code&to=" * HTTP.escapeuri(path))
end

"""
    hosted_ended_response(why) -> HTTP.Response

`/.zemi/ended?why=member|signin` on a hosted hub's host: where a notebook page goes once its person
can no longer use the hub. It says so and offers nothing further, clears the browser's cache and
storage for the hub's host, so nothing of the notebook stays in the browser, and ends the hub's
cookie. It leaves other cookies alone: `Clear-Site-Data` would clear them for the whole domain,
signing the person out of the knowledge base too.
"""
function hosted_ended_response(why::AbstractString)
    lead = why == "signin" ? "Your sign-in to this notebook's project has lapsed. Sign in to the knowledge base again to come back." :
                             "You are no longer a member of this notebook's project."
    html = """<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Access ended</title><style>body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;
        background:#0d1020;color:#e8eaf2;font:15px/1.5 -apple-system,"Helvetica Neue",sans-serif}
        div{max-width:440px;padding:26px 30px;border-radius:12px;background:#151a2b;border:1px solid #2c3454;text-align:center}
        h1{margin:0 0 8px;font-size:19px;font-weight:600}p{margin:0;color:#aab2cc}</style></head>
        <body><div role="alertdialog" aria-labelledby="h"><h1 id="h">Your access to this notebook ended</h1>
        <p>$(lead) You can close this page.</p></div></body></html>"""
    return HTTP.Response(200, ["Content-Type" => "text/html; charset=utf-8", "Cache-Control" => "no-store",
                               "Clear-Site-Data" => "\"cache\", \"storage\"",
                               "Set-Cookie" => "$HOSTED_COOKIE=; Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=0"], html)
end

"""
    hosted_response(kb, req, parts, params) -> HTTP.Response

`/.zemi/*` on a hosted project's hub host: `enter` redeems a code for the hub's cookie; `check` is
Caddy's question before each request to the hub (200 with who is asking, or sent to sign in); `ended`
is where a page goes once its person can no longer use the hub (`hosted_ended_response`); `ticket`
is a room ticket for the person, so they join a notebook's room as themselves. With the secret the hub
shares with the knowledge base, the hub itself is given `hub-ticket`, a ticket to a notebook's room as
the project's server (its CURVE key, sent with it, vouched for there from then on; the notebook's
card, sent with it, recorded for Working now), `hub-keys`,
the keys vouched for in its project's rooms, `agent`, its Agent panel's calls to Kaimon's agent
tools (hosted_agents.jl), and `dataset/…`, the knowledge base as its notebooks read it (dataset_live.jl).
"""
function hosted_response(kb::KB, req::HTTP.Request, parts, params)
    s = hosted_slate(kb)
    site = hosted_site(kb, req)
    (s === nothing || site === nothing) && return HTTP.Response(404)
    project, host, app = site.project, site.host, !isempty(site.app)
    base = kb.config.shared.base_url
    if parts == [".zemi", "enter"]
        c = lock(() -> pop!(HOSTED_CODES, get(params, "code", ""), nothing), HOSTED_LOCK)
        (c === nothing || c.expires < time() || c.project != project) &&
            return HTTP.Response(400, ["Content-Type" => "text/plain; charset=utf-8"], "That link has been used or has expired.")
        secret = new_secret()
        lock(() -> (HOSTED_SESSIONS[secret_hash(secret)] = (; user_id = c.user_id, project, expires = time() + 3600HOSTED_SESSION_HOURS)), HOSTED_LOCK)
        to = get(params, "to", "/")
        (startswith(to, "/") && !startswith(to, "//")) || (to = "/")
        return redirect(to, ["Set-Cookie" => "$HOSTED_COOKIE=$secret; Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=$(3600HOSTED_SESSION_HOURS)"])
    end
    # An app is signed in to and checked like the hub; the hub's own business is the hub's alone.
    app && !(parts in ([".zemi", "check"], [".zemi", "ended"])) && return HTTP.Response(404)
    if length(parts) >= 2 && parts[1:2] == [".zemi", "dataset"] && req.method == "GET"
        hosted_hub_secret(kb, req, project) || return json_response(Dict("error" => "Not this project's hub"); status = 403)
        return hosted_dataset_response(kb, req, project)
    elseif parts == [".zemi", "hub-ticket"] && req.method == "POST"
        hosted_hub_secret(kb, req, project) || return json_response(Dict("error" => "Not this project's hub"); status = 403)
        body = try JSON.parse(String(req.body)) catch; Dict() end
        key = string(get(body, "hub_key", ""))
        length(key) == 40 || return json_response(Dict("error" => "A hub key is 40 characters of Z85"); status = 400)
        lock(() -> (HOSTED_HUB_KEYS[project] = key), HOSTED_LOCK)
        doc = string(get(body, "document", ""))
        t = collab_ticket!(kb, hosted_server(project), project, doc)
        # What the hub says of the notebook, for Working now (working_now.jl): its title and outline, and
        # its address on the hub's host, where people drop in.
        nb = get(body, "notebook", nothing)
        nb isa AbstractDict && try
            room_notebook!(kb, hosted_server(project), project, doc; title = string(get(nb, "title", "")),
                           outline = get(nb, "outline", String[]), show = string(get(nb, "show", "")),
                           drop_in = string(get(nb, "drop_in", "")), hub = "hosted", address = string(get(nb, "address", "")),
                           source = get(nb, "source", nothing))
        catch e
            @warn "A hosted hub's notebook card was not recorded" project exception = e
        end
        return json_response(Dict(pairs(t)..., "kb" => base, "project" => project, "hub_keys" => room_hub_keys(kb, project)))
    elseif parts == [".zemi", "hub-keys"] && req.method == "GET"
        hosted_hub_secret(kb, req, project) || return json_response(Dict("error" => "Not this project's hub"); status = 403)
        return json_response(Dict("keys" => room_hub_keys(kb, project)))
    elseif parts == [".zemi", "agent"] && req.method == "POST"
        return hosted_agent_response(kb, req, project)
    end
    parts == [".zemi", "ended"] && return hosted_ended_response(get(params, "why", ""))
    caller = hosted_caller(kb, req, project)
    if parts == [".zemi", "check"]
        if caller.via == :anonymous || project_access(kb, caller, project) < CONTRIBUTE
            # A page is sent to sign in; anything else (the page's own requests, its socket) is refused:
            # 403 for someone who is not, or is no longer, a contributor, and 401 for a cookie that
            # names no one, which is how the hub tells lost membership from a lapsed sign-in.
            uri = HTTP.header(req, "X-Forwarded-Uri", "/")
            page = req.method == "GET" && occursin("text/html", HTTP.header(req, "Accept", ""))
            page && return redirect("$base/hosted/enter?to=" * HTTP.escapeuri("https://$host$uri"))
            revoked = lock(() -> haskey(HOSTED_REVOKED, secret_hash(cookie(req, HOSTED_COOKIE))), HOSTED_LOCK)
            return caller.via == :anonymous && !revoked ?
                HTTP.Response(401, ["Content-Type" => "text/plain; charset=utf-8"], "Sign in at $base first.") :
                HTTP.Response(403, ["Content-Type" => "text/plain; charset=utf-8"], "You are not one of $(project)'s contributors.")
        end
        # A hub the knowledge base runs, asleep: a page is sent to enter, which starts it and waits;
        # anything else is told to come back.
        if !app && s.containers !== nothing && !hub_up(s, project)
            uri = HTTP.header(req, "X-Forwarded-Uri", "/")
            req.method == "GET" && occursin("text/html", HTTP.header(req, "Accept", "")) &&
                return redirect("$base/hosted/enter?to=" * HTTP.escapeuri("https://$host$uri"))
            return HTTP.Response(503, ["Content-Type" => "text/plain; charset=utf-8", "Retry-After" => "10"], "$(project)'s hub is starting.")
        end
        app || hub_active!(project)
        return HTTP.Response(200, ["X-Zemi-User" => string(caller.user_id), "X-Zemi-Name" => caller_name(caller),
                                   "X-Zemi-Project" => project])
    elseif parts == [".zemi", "ticket"] && req.method == "POST"
        caller.via == :anonymous && return json_response(Dict("error" => "Sign in first"); status = 401)
        HTTP.header(req, "Origin", "") == "https://$host" || return json_response(Dict("error" => "Only from the hub's pages"); status = 403)
        body = try JSON.parse(String(req.body)) catch; Dict() end
        t = collab_ticket!(kb, caller, project, string(get(body, "document", "")))
        return json_response(Dict(pairs(t)..., "ws" => replace(base, r"^http" => "ws") * t.path * "?ticket=" * t.ticket, "kb" => base, "project" => project))
    end
    return HTTP.Response(404)
end
