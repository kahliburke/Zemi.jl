# Signing in to /mcp with OAuth 2.1, as MCP clients such as claude.ai's connectors do instead of a
# pasted token: the discovery documents (RFC 8414, RFC 9728), dynamic client registration (RFC 7591),
# the authorization code flow with PKCE (S256 only), and refresh tokens. A person approves a client on
# a page of the service, signed in; what the client gets is one of that person's API tokens (see
# accounts.jl), so /mcp treats it as any other: it acts for them, within their roles and projects, and
# shows in their tokens, where revoking it ends the connection. Its secret lasts an hour and is
# replaced in place on each refresh. Scope `library` asks for a token of the `library` permission
# alone, for the API rather than /mcp: `zemi connect`'s, keeping a folder in step with one's library.

migration!(17, ["ALTER TABLE oauth_codes ADD COLUMN scope TEXT NOT NULL DEFAULT 'mcp'",
                "ALTER TABLE api_tokens ADD COLUMN scope TEXT"])

# A knowledge base run for one person approves clients too, for the person who runs it, who has no
# account: a code and a token of theirs have no `user_id`. SQLite cannot drop a NOT NULL, so the two
# tables are made again, their columns in the order they were added.
migration!(23, [
    """CREATE TABLE api_tokens_new (
        id INTEGER PRIMARY KEY,
        user_id INTEGER REFERENCES users(id) ON DELETE CASCADE,
        name TEXT NOT NULL,
        token_hash TEXT NOT NULL UNIQUE,
        prefix TEXT NOT NULL,
        permissions TEXT NOT NULL,
        created_at TEXT NOT NULL,
        expires_at TEXT,
        last_used TEXT,
        revoked_at TEXT,
        projects TEXT,
        client_id TEXT,
        refresh_hash TEXT,
        scope TEXT)""",
    "INSERT INTO api_tokens_new SELECT * FROM api_tokens",
    "DROP TABLE api_tokens",
    "ALTER TABLE api_tokens_new RENAME TO api_tokens",
    "CREATE UNIQUE INDEX api_tokens_refresh ON api_tokens (refresh_hash) WHERE refresh_hash IS NOT NULL",
    """CREATE TABLE oauth_codes_new (
        code_hash TEXT PRIMARY KEY,
        client_id TEXT NOT NULL REFERENCES oauth_clients(client_id) ON DELETE CASCADE,
        user_id INTEGER REFERENCES users(id) ON DELETE CASCADE,
        redirect_uri TEXT NOT NULL,
        challenge TEXT NOT NULL,
        expires_at TEXT NOT NULL,
        scope TEXT NOT NULL DEFAULT 'mcp')""",
    "INSERT INTO oauth_codes_new SELECT * FROM oauth_codes",
    "DROP TABLE oauth_codes",
    "ALTER TABLE oauth_codes_new RENAME TO oauth_codes"])

"""
What a client may ask for: the tools at /mcp, one's library through the API, reading the knowledge
base through the API (its pages' data, search, the bibliography), as a notebook citing it does,
seeing the projects' tasks and findings, as notes showing them do, or changing the projects' work,
as a notebook written together with others in a project does (see collab.jl).
"""
const OAUTH_SCOPES = ("mcp", "library", "read", "tasks.view", "tasks.edit")

"The scopes whose tokens act at the API, each with the one permission of its name."
const API_SCOPES = ("library", "read", "tasks.view", "tasks.edit")

"The scopes a knowledge base run for one person offers: it has no /mcp."
const OWNER_SCOPES = API_SCOPES

"""
    api_scope(scope) -> Bool

Whether `scope`, scopes separated by spaces as OAuth gives them, is for the API: one or more of
`API_SCOPES`, whose tokens have those permissions alone.
"""
api_scope(scope::AbstractString) = (names = split(scope); !isempty(names) && all(in(API_SCOPES), names))

"""
    offered_scope(scope, scopes) -> Union{String,Nothing}

`scope` as it is kept, if `scopes` offers it: one of them, or several of the API's (in a set order);
`nothing` if not. Several including `mcp` are `mcp`, whose token has all the person's permissions,
the API scopes' among them: clients such as claude.ai ask for every scope the server lists.
"""
function offered_scope(scope::AbstractString, scopes)
    scope in scopes && return String(scope)
    names = unique(split(scope))
    !isempty(names) && all(in(scopes), names) || return nothing
    "mcp" in names && return "mcp"
    api_scope(scope) || return nothing
    return join(sort(names), " ")
end

"How long an access token, an authorization code and an unused refresh token last."
const OAUTH_ACCESS = Hour(1)
const OAUTH_CODE = Minute(5)
const OAUTH_REFRESH = Day(90)

"The service's address as clients reach it: the configured `base_url`, or this request's host."
oauth_base(sh::SharedConfig, req::HTTP.Request) =
    !isempty(sh.base_url) ? rstrip(sh.base_url, '/') : "http://" * HTTP.header(req, "Host", "127.0.0.1:$(sh.port)")

"""
    owner_base(req) -> String

A knowledge base run for one person, as its owner opens it: the development server's address in
development, else where it is served (`http://localhost:<port>`), else this request's host. Its
approval page is at that address because the owner's browser holds the knowledge base's key for it;
a request passed on by the development server names the service's own host instead.
"""
function owner_base(req::HTTP.Request)
    for at in (DEV_URL[], SERVED_AT[])
        isempty(at) || return String(rstrip(at, '/'))
    end
    return "http://" * HTTP.header(req, "Host", "127.0.0.1")
end

"Where a client finds how to sign in to /mcp (RFC 9728), named in /mcp's 401 answer."
resource_metadata_url(base::AbstractString) = "$base/.well-known/oauth-protected-resource/mcp"

oauth_protected_resource(base) = Dict("resource" => "$base/mcp", "authorization_servers" => [base],
                                      "bearer_methods_supported" => ["header"], "resource_name" => "Knowledge base")

oauth_server_metadata(base; scopes = OAUTH_SCOPES) = Dict(
    "issuer" => base, "authorization_endpoint" => "$base/oauth/authorize", "token_endpoint" => "$base/oauth/token",
    "registration_endpoint" => "$base/oauth/register", "response_types_supported" => ["code"],
    "grant_types_supported" => ["authorization_code", "refresh_token"], "code_challenge_methods_supported" => ["S256"],
    "token_endpoint_auth_methods_supported" => ["none"], "scopes_supported" => collect(scopes))

"""
The hosts a client may be sent back to over https: those of the MCP clients people connect. Anyone
may register a client and name it anything, so a client sent back to any other host could be
someone's own, collecting the codes of those it tricks into connecting it.
"""
const OAUTH_REDIRECT_HOSTS = ("claude.ai", "claude.com")

"Whether `u` is an http address back to this machine, as a client running on it is sent back to."
loopback_redirect(u::HTTP.URI) = u.scheme == "http" && u.host in ("localhost", "127.0.0.1", "[::1]", "::1")

"A redirect address a client may register: https to `OAUTH_REDIRECT_HOSTS`, or http back to this machine (for local clients)."
function allowed_redirect(uri::AbstractString)
    u = try HTTP.URI(uri) catch; return false end
    isempty(u.fragment) || return false
    u.scheme == "https" && lowercase(u.host) in OAUTH_REDIRECT_HOSTS && return true
    return loopback_redirect(u)
end

"""
    registered_redirect(uri, registered) -> Bool

Whether `uri` is one of the addresses a client `registered`: the same address, or for one back to
this machine, the same but for its port (RFC 8252 §7.3), since a local client listens on whatever
port is free when it signs in.
"""
function registered_redirect(uri::AbstractString, registered)
    uri in registered && return true
    u = try HTTP.URI(uri) catch; return false end
    loopback_redirect(u) || return false
    path(x) = isempty(x.path) ? "/" : x.path
    return any(registered) do r
        v = try HTTP.URI(r) catch; return false end
        loopback_redirect(v) && v.host == u.host && path(v) == path(u) && v.query == u.query
    end
end

tryparse_host(uri::AbstractString) = (u = try HTTP.URI(uri) catch; nothing end; u === nothing || isempty(u.host) ? nothing : u.host)

"""
    register_client!(kb, request) -> Dict

Register a client (RFC 7591): `request` names it (`client_name`) and the addresses it is sent back
to (`redirect_uris`). A public client, with no secret: PKCE is what binds a code to it. Returns the
registration, with its `client_id`.

Of the addresses asked for, those clients may be sent back to (see [`allowed_redirect`](@ref)) are
registered and the others left out; the registration returned lists the ones kept. A client may
ask for addresses of its own beside one back to this machine (an editor registers both and uses
whichever the server keeps). One with none that may be kept is refused.
"""
function register_client!(kb::KB, request::AbstractDict)
    asked = get(request, "redirect_uris", nothing)
    uris = asked isa AbstractVector ? String[u for u in asked if u isa AbstractString && allowed_redirect(u)] : String[]
    isempty(uris) &&
        error("invalid_redirect_uri: give redirect_uris, at least one https to $(join(OAUTH_REDIRECT_HOSTS, " or ")), or http to localhost")
    method = get(request, "token_endpoint_auth_method", "none")
    method == "none" || error("invalid_client_metadata: only public clients (token_endpoint_auth_method none)")
    name = strip(string(get(request, "client_name", "")))
    name = isempty(name) ? "MCP client" : first(name, 80)
    id = "zemic_" * first(new_secret(), 24)
    now = now_iso()
    execute!(kb, "INSERT INTO oauth_clients (client_id, name, redirect_uris, created_at) VALUES (?, ?, ?, ?)",
             (id, name, JSON.json(uris), now))
    return Dict("client_id" => id, "client_name" => name, "redirect_uris" => uris, "client_id_issued_at" => round(Int, time()),
                "token_endpoint_auth_method" => "none", "grant_types" => ["authorization_code", "refresh_token"],
                "response_types" => ["code"])
end

"""
    authorization_request(kb, params; scopes = OAUTH_SCOPES) -> NamedTuple

Check an authorization request: a code (`response_type`) for a registered client, sent back to one
of its addresses, with an S256 challenge, for one of `scopes` (`mcp` when none is named).
Returns `(; client_id, client_name, redirect_uri, state, challenge, scope)`. A request that cannot be sent back (no such client, or an address it did not register)
is refused outright; any other problem is `(; …, error)`, for the client to be told at its address.
"""
function authorization_request(kb::KB, params::AbstractDict; scopes = OAUTH_SCOPES)
    id = get(params, "client_id", "")
    r = query(kb, "SELECT * FROM oauth_clients WHERE client_id = ?", (id,))
    isempty(r) && error("No such client")
    c = first(r)
    uri = get(params, "redirect_uri", "")
    registered = String.(JSON.parse(c.redirect_uris))
    isempty(uri) && length(registered) == 1 && (uri = only(registered))
    registered_redirect(uri, registered) || error("That address is not one the client registered")
    allowed_redirect(uri) || error("That address is not one clients may be sent back to")
    asked = strip(get(params, "scope", ""))
    scope = offered_scope(isempty(asked) ? "mcp" : asked, scopes)
    out = (; client_id = String(id), client_name = String(c.name), redirect_uri = String(uri), state = get(params, "state", ""),
             challenge = get(params, "code_challenge", ""), scope = something(scope, String(asked)))
    problem = get(params, "response_type", "") != "code" ? "unsupported_response_type" :
              isempty(out.challenge) || get(params, "code_challenge_method", "") != "S256" ? "invalid_request" :
              scope === nothing ? "invalid_scope" : ""
    return merge(out, (; error = problem))
end

"The address to send the browser back to, with `fields` added to its query."
function back_to(uri::AbstractString, fields::Pair...)
    u = HTTP.URI(uri)
    q = [collect(HTTP.queryparams(u)); [String(k) => String(v) for (k, v) in fields if !isempty(v)]]
    return string(HTTP.URI(u; query = HTTP.escapeuri(q)))
end

"""
    issue_code!(kb, request, uid) -> String

Person `uid` approved `request` (see [`authorization_request`](@ref)), or with `uid` `nothing` the
person who runs a knowledge base for one person: the address to send the browser back to, with a
code good once, for five minutes, to this client with this verifier.
"""
function issue_code!(kb::KB, request, uid::Union{Integer,Nothing})
    code = "zemio_" * new_secret()
    execute!(kb, "DELETE FROM oauth_codes WHERE expires_at < ?", (now_iso(),))
    execute!(kb, "INSERT INTO oauth_codes (code_hash, client_id, user_id, redirect_uri, challenge, expires_at, scope) VALUES (?, ?, ?, ?, ?, ?, ?)",
             (secret_hash(code), request.client_id, uid, request.redirect_uri, request.challenge, iso_in(OAUTH_CODE), request.scope))
    return back_to(request.redirect_uri, "code" => code, "state" => request.state)
end

"The S256 challenge of a PKCE verifier."
pkce_challenge(verifier::AbstractString) =
    rstrip(replace(base64encode(sha256(verifier)), '+' => '-', '/' => '_'), '=')

struct OAuthError <: Exception
    code::String
    description::String
end
Base.showerror(io::IO, e::OAuthError) = print(io, e.code, ": ", e.description)

"""
    oauth_token!(kb, form) -> Dict

The token endpoint: exchange a code (`grant_type=authorization_code`, with `code_verifier`) or a
refresh token (`grant_type=refresh_token`) for an access token and a new refresh token. A code
makes a token for its person (or the person who runs a knowledge base for one person), named for
the client, with their permissions (for scopes of `API_SCOPES`, those alone, where they have them); a refresh replaces that token's secrets in place, so the old
ones stop working. Refuses (`OAuthError`) what does not match.
"""
function oauth_token!(kb::KB, form::AbstractDict)
    grant = get(form, "grant_type", "")
    client = get(form, "client_id", "")
    access, refresh = "zemi_" * new_secret(), "zemir_" * new_secret()
    scope = "mcp"
    if grant == "authorization_code"
        code = get(form, "code", "")
        # Taken and removed in one step, so two requests with one code cannot both have it.
        r = transaction(kb) do
            rows = query(kb, "SELECT * FROM oauth_codes WHERE code_hash = ?", (secret_hash(code),))
            execute!(kb, "DELETE FROM oauth_codes WHERE code_hash = ?", (secret_hash(code),))   # good once
            rows
        end
        isempty(r) && throw(OAuthError("invalid_grant", "unknown or used code"))
        c = first(r)
        c.expires_at < now_iso() && throw(OAuthError("invalid_grant", "the code expired"))
        c.client_id == client || throw(OAuthError("invalid_grant", "the code is another client's"))
        c.redirect_uri == get(form, "redirect_uri", c.redirect_uri) || throw(OAuthError("invalid_grant", "another redirect_uri"))
        pkce_challenge(get(form, "code_verifier", "")) == c.challenge || throw(OAuthError("invalid_grant", "the code_verifier does not match"))
        name = String(scalar(kb, "SELECT name FROM oauth_clients WHERE client_id = ?", (client,)))
        scope = String(c.scope)
        owner = ismissing(c.user_id)                  # the person who runs it for one person
        perms = collect(owner ? PERMISSION_NAMES : user_permissions(kb, c.user_id))
        api_scope(scope) && (perms = intersect(perms, split(scope)))
        execute!(kb, """INSERT INTO api_tokens (user_id, name, token_hash, prefix, permissions, created_at, expires_at, client_id, refresh_hash, scope)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                 (c.user_id, "$name (connected)", secret_hash(access), first(access, 10), JSON.json(perms), now_iso(),
                  iso_in(OAUTH_ACCESS), client, secret_hash(refresh), scope))
        audit!(kb, owner ? owner_caller(kb, :session) : account_caller(kb, c.user_id, :session), "oauth.connect"; detail = Dict("client" => name))
    elseif grant == "refresh_token"
        r = query(kb, "SELECT * FROM api_tokens WHERE refresh_hash = ?", (secret_hash(get(form, "refresh_token", "")),))
        isempty(r) && throw(OAuthError("invalid_grant", "unknown refresh token"))
        t = first(r)
        ismissing(t.revoked_at) || throw(OAuthError("invalid_grant", "the connection was revoked"))
        t.client_id == client || throw(OAuthError("invalid_grant", "the refresh token is another client's"))
        coalesce(t.last_used, t.created_at) < iso_in(-OAUTH_REFRESH) && throw(OAuthError("invalid_grant", "the refresh token expired"))
        scope = String(coalesce(t.scope, "mcp"))
        execute!(kb, "UPDATE api_tokens SET token_hash = ?, prefix = ?, expires_at = ?, refresh_hash = ?, last_used = ? WHERE id = ?",
                 (secret_hash(access), first(access, 10), iso_in(OAUTH_ACCESS), secret_hash(refresh), now_iso(), t.id))
    else
        throw(OAuthError("unsupported_grant_type", "authorization_code or refresh_token"))
    end
    return Dict("access_token" => access, "token_type" => "Bearer", "expires_in" => Dates.value(Second(OAUTH_ACCESS)),
                "refresh_token" => refresh, "scope" => scope)
end

# ── Pages and routes ──────────────────────────────────────────────────────────────────────────────

attr_escape(s) = html_escape(s)          # a field's value in a form

"What a client given `scope` could do, as `who`, in a sentence or two of the approval page."
function scope_text(scope::AbstractString, who::AbstractString)
    names = split(scope)
    api_scope(scope) || return "It would act as $who, with your roles and projects."
    names == ["library"] && return "It would keep your library in step with a folder, as $who: read and write your library's files, and nothing else."
    names == ["read"] && return "It would read this knowledge base as $who: its documents, search and bibliography. It changes nothing."
    seen = String[]
    "read" in names && push!(seen, "its documents, search and bibliography")
    "tasks.view" in names && push!(seen, "the tasks and findings of your projects")
    changes = String[]
    "library" in names && push!(changes, "read and write your library's files")
    "tasks.edit" in names && push!(changes, "change your projects' work and write their documents with others")
    isempty(seen) && return "It would, as $who, " * join(changes, ", and ") * ". It changes nothing else."
    what = "It would read this knowledge base as $who: " * join(seen, "; ")
    isempty(changes) && return what * ". It changes nothing."
    return what * "; and " * join(changes, ", and ") * ". It changes nothing else."
end

"""
The page where a signed-in person (or the person who runs a knowledge base for one person, `owner`)
approves a client: who asks, as whom it would act, and what it could do, with Allow and Deny. The
request's fields ride along in the form. Its colors are `theme`'s, the asking app's (see [`service_colors`](@ref)).
"""
function consent_page(request, who::AbstractString, params::AbstractDict, form_key::AbstractString; owner::Bool = false,
                      theme::AbstractString = "")
    fields = join(("<input type=\"hidden\" name=\"$(attr_escape(k))\" value=\"$(attr_escape(v))\">" for (k, v) in params), "")
    style = """.a{display:flex;gap:.6rem;margin-top:1.5rem}button{flex:1;padding:.7rem 1rem;border-radius:8px;border:0;font:inherit;font-weight:600;cursor:pointer}
               .y{background:var(--brand);color:var(--bg)}.n{background:var(--muted);color:var(--fg)}"""
    return service_page("Connect $(request.client_name)", """
        <p>$(scope_text(request.scope, "<b>$(html_escape(who))</b>")) It is sent back to
        <b>$(html_escape(something(tryparse_host(request.redirect_uri), request.redirect_uri)))</b>.</p>
        <p>Revoke it $(owner ? "in Settings, under Connections" : "under Your account, Tokens").</p>
        <form method="post" action="/oauth/authorize">$fields<input type="hidden" name="form_key" value="$(attr_escape(form_key))">
        <div class="a"><button class="n" name="decision" value="deny">Deny</button><button class="y" name="decision" value="allow">Allow</button></div>
        </form>"""; style, theme)
end

"""
    oauth_response(kb, sh, req, parts, params; owner = false) -> HTTP.Response

Answer `/.well-known/oauth-*` and `/oauth/…`: the discovery documents, client registration, the
approval page, and the token endpoint. In the shared service a signed-in person approves; with
`owner`, in a knowledge base run for one person, the person who runs it, whose browser holds its key
(the approval page is only reached past it, see `respond_service`), for the scopes it offers
(`OWNER_SCOPES`).
"""
function oauth_response(kb::KB, sh::SharedConfig, req::HTTP.Request, parts, params; owner::Bool = false)
    scopes = owner ? OWNER_SCOPES : OAUTH_SCOPES
    base = owner ? owner_base(req) : oauth_base(sh, req)
    nostore = ["Content-Type" => "application/json", "Cache-Control" => "no-store"]
    jsonr(x; status = 200) = HTTP.Response(status, nostore, JSON.json(x))
    html(s; status = 200) = HTTP.Response(status, ["Content-Type" => "text/html; charset=utf-8", "Cache-Control" => "no-store",
                                                    "X-Frame-Options" => "DENY"], s)
    problem(code, text) = jsonr(Dict("error" => code, "error_description" => text); status = 400)
    if parts[1] == ".well-known"
        length(parts) >= 2 && parts[2] == "oauth-protected-resource" && return jsonr(oauth_protected_resource(base))
        length(parts) >= 2 && parts[2] == "oauth-authorization-server" && return jsonr(oauth_server_metadata(base; scopes))
        return HTTP.Response(404)
    elseif parts == ["oauth", "register"] && req.method == "POST"
        body = try json_body(req) catch; nothing end
        body isa AbstractDict || return problem("invalid_client_metadata", "a JSON object")
        return try jsonr(register_client!(kb, body); status = 201) catch e
            msg = reason(e)
            msg === nothing && rethrow()
            code, text = occursin(": ", msg) ? split(msg, ": "; limit = 2) : ("invalid_client_metadata", msg)
            problem(code, text)
        end
    elseif parts == ["oauth", "token"] && req.method == "POST"
        form = form_body(req)
        return try jsonr(oauth_token!(kb, form)) catch e
            e isa OAuthError ? problem(e.code, e.description) : rethrow()
        end
    elseif parts == ["oauth", "authorize"]
        fields = req.method == "POST" ? form_body(req) : params
        # As the app asking is, light or dark (`theme`), where it says.
        theme = get(fields, "theme", "") in ("dark", "light") ? fields["theme"] : ""
        page(title, body) = service_page(title, body; theme)
        request = try authorization_request(kb, fields; scopes) catch e
            msg = reason(e)
            msg === nothing && rethrow()
            return html(page("Not connected", "<p>$(html_escape(msg)).</p>"); status = 400)
        end
        isempty(request.error) || return redirect(back_to(request.redirect_uri, "error" => request.error, "state" => request.state))
        keep() = Dict(k => v for (k, v) in fields if k in ("client_id", "redirect_uri", "state", "code_challenge",
                                                            "code_challenge_method", "response_type", "scope", "resource", "theme"))
        if owner
            # Bound to the knowledge base's key, which only its owner's browser has: no other page can
            # post an approval here.
            key = secret_hash("oauth|$(local_key(kb.config))|$(request.client_id)|$(request.redirect_uri)")
            req.method == "GET" && return html(consent_page(request, (n = local_caller(kb).name; n == "this machine" ? "you" : n), keep(), key; owner = true, theme))
            get(fields, "form_key", "") == key || return html(page("Not connected", "<p>This approval did not come from this knowledge base's page.</p>"); status = 403)
            get(fields, "decision", "") == "allow" ||
                return redirect(back_to(request.redirect_uri, "error" => "access_denied", "state" => request.state))
            return redirect(issue_code!(kb, request, nothing))
        end
        session = cookie(req, SESSION_COOKIE)
        caller = session_caller(kb, session)
        caller.via == :session || return redirect("/auth/sign-in?return_to=" * HTTP.escapeuri(req.target))
        # An admin viewing as someone acts for them in nothing that outlasts the view, as tokens do.
        caller.admin === nothing ||
            return html(page("Not connected", "<p>Stop viewing as $(html_escape(caller.name)) to connect a client as yourself.</p>"); status = 403)
        # The approval comes from the page this service showed this person for this client.
        key = secret_hash("oauth|$session|$(request.client_id)|$(request.redirect_uri)")
        req.method == "GET" && return html(consent_page(request, caller_label(caller), keep(), key; theme))
        get(fields, "form_key", "") == key || return html(page("Not connected", "<p>This approval did not come from this service's page.</p>"); status = 403)
        get(fields, "decision", "") == "allow" ||
            return redirect(back_to(request.redirect_uri, "error" => "access_denied", "state" => request.state))
        return redirect(issue_code!(kb, request, caller.user_id))
    end
    return HTTP.Response(404)
end
