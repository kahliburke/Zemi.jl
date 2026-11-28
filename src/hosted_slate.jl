# A Slate hub the knowledge base hosts (ZEMI-330, an exploration): a project's notebooks, kept and run
# on the server, opened in the browser by the project's members at a host of the hub's own
# (`slate.<base host>`). Caddy serves that host: `/.zemi/*` it sends here, and every other request it
# first asks `/.zemi/check` about (`forward_auth`), passing it on to the hub with who is asking.
#
# The hub runs the members' code, so it is never given the knowledge base's own session cookie. A
# person is sent to the knowledge base, where they are signed in, which hands back a one-time code;
# the code becomes a cookie for the hub's host that is good for the hub and nothing else.
#
# Configured for the exploration by `ZEMI_HOSTED_SLATE` = "<host> <project>", e.g.
# "slate.example.org WT". Sessions are kept in memory: after a restart people are sent through again.

const HOSTED_COOKIE = "zemi_hosted"
const HOSTED_CODES = Dict{String,NamedTuple}()      # one-time code → (; user_id, to, expires)
const HOSTED_SESSIONS = Dict{String,NamedTuple}()   # secret hash → (; user_id, expires)
const HOSTED_LOCK = ReentrantLock()
const HOSTED_SESSION_HOURS = 12

"The hosted hub's host and project, or `nothing` when there is none."
function hosted_slate()
    v = split(strip(get(ENV, "ZEMI_HOSTED_SLATE", "")))
    length(v) == 2 || return nothing
    return (; host = lowercase(String(v[1])), project = uppercase(String(v[2])))
end

hosted_request(req::HTTP.Request, h) = h !== nothing && lowercase(first(split(HTTP.header(req, "Host", ""), ':'))) == h.host

function hosted_caller(kb::KB, req::HTTP.Request)
    secret = cookie(req, HOSTED_COOKIE)
    isempty(secret) && return ANONYMOUS
    s = lock(() -> get(HOSTED_SESSIONS, secret_hash(secret), nothing), HOSTED_LOCK)
    (s === nothing || s.expires < time()) && return ANONYMOUS
    return account_caller(kb, s.user_id, :session)
end

"""
    hosted_enter_response(kb, req, params) -> HTTP.Response

`/hosted/enter?to=<address on the hub's host>`, on the knowledge base's own host: for a member of the
hosted project who is signed in here, a one-time code, and on to the hub's host to redeem it.
"""
function hosted_enter_response(kb::KB, req::HTTP.Request, params)
    h = hosted_slate()
    h === nothing && return HTTP.Response(404)
    caller = shared_caller(kb, req)
    caller.via == :anonymous && return redirect("/auth/sign-in?return_to=" * HTTP.escapeuri(req.target))
    to = get(params, "to", "/")
    path = startswith(to, "https://$(h.host)/") ? to[length("https://$(h.host)")+1:end] : startswith(to, "/") && !startswith(to, "//") ? to : "/"
    project_access(kb, caller, h.project) >= CONTRIBUTE ||
        return HTTP.Response(403, ["Content-Type" => "text/plain; charset=utf-8"], "The hosted notebooks are $(h.project)'s: you are not one of its contributors.")
    code = bytes2hex(rand(SECRET_RNG, UInt8, 24))
    lock(HOSTED_LOCK) do
        filter!(((_, c),) -> c.expires > time(), HOSTED_CODES)
        HOSTED_CODES[code] = (; user_id = caller.user_id, expires = time() + 60)
    end
    return redirect("https://$(h.host)/.zemi/enter?code=$code&to=" * HTTP.escapeuri(path))
end

"""
    hosted_response(kb, req, parts, params) -> HTTP.Response

`/.zemi/*` on the hub's host: `enter` redeems a code for the hub's cookie; `check` is Caddy's question
before each request to the hub (200 with who is asking, or sent to sign in); `ticket` is a room ticket
for the person, so they join a notebook's room as themselves.
"""
function hosted_response(kb::KB, req::HTTP.Request, parts, params)
    h = hosted_slate()
    base = kb.config.shared.base_url
    if parts == [".zemi", "enter"]
        c = lock(() -> pop!(HOSTED_CODES, get(params, "code", ""), nothing), HOSTED_LOCK)
        (c === nothing || c.expires < time()) && return HTTP.Response(400, ["Content-Type" => "text/plain; charset=utf-8"], "That link has been used or has expired.")
        secret = new_secret()
        lock(() -> (HOSTED_SESSIONS[secret_hash(secret)] = (; user_id = c.user_id, expires = time() + 3600HOSTED_SESSION_HOURS)), HOSTED_LOCK)
        to = get(params, "to", "/")
        (startswith(to, "/") && !startswith(to, "//")) || (to = "/")
        return redirect(to, ["Set-Cookie" => "$HOSTED_COOKIE=$secret; Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=$(3600HOSTED_SESSION_HOURS)"])
    end
    caller = hosted_caller(kb, req)
    if parts == [".zemi", "check"]
        if caller.via == :anonymous || project_access(kb, caller, h.project) < CONTRIBUTE
            # A page is sent to sign in; anything else (the page's own requests, its socket) is refused.
            uri = HTTP.header(req, "X-Forwarded-Uri", "/")
            page = req.method == "GET" && occursin("text/html", HTTP.header(req, "Accept", ""))
            return page ? redirect("$base/hosted/enter?to=" * HTTP.escapeuri("https://$(h.host)$uri")) :
                          HTTP.Response(401, ["Content-Type" => "text/plain; charset=utf-8"], "Sign in at $base first.")
        end
        return HTTP.Response(200, ["X-Zemi-User" => string(caller.user_id), "X-Zemi-Name" => caller_name(caller),
                                   "X-Zemi-Project" => h.project])
    elseif parts == [".zemi", "ticket"] && req.method == "POST"
        caller.via == :anonymous && return json_response(Dict("error" => "Sign in first"); status = 401)
        HTTP.header(req, "Origin", "") == "https://$(h.host)" || return json_response(Dict("error" => "Only from the hub's pages"); status = 403)
        body = try JSON.parse(String(req.body)) catch; Dict() end
        t = collab_ticket!(kb, caller, h.project, string(get(body, "document", "")))
        return json_response(Dict(pairs(t)..., "ws" => replace(base, r"^http" => "ws") * t.path * "?ticket=" * t.ticket, "kb" => base, "project" => h.project))
    end
    return HTTP.Response(404)
end
