# The shared service: accounts, roles, sessions, tokens, quotas and the audit log, and signing in
# through an OIDC provider and GitHub, both played by a stand-in served here.

shared_config(; kw...) = K.SharedConfig(; base_url = "http://127.0.0.1:8800", admins = ["boss@example.org"], kw...)

@zset "accounts" begin
    kb = open_kb(temp_config())
    K.ensure_roles!(kb)
    @test Set(r.name for r in K.roles(kb)) == Set(["Reader", "Learner", "Curator", "Admin"])
    # Attaching a notebook, which the site build runs, is for curators, not learners.
    role(n) = only(filter(r -> r.name == n, K.roles(kb)))
    @test !("notebook.upload" in role("Learner").permissions) && "notebook.upload" in role("Curator").permissions
    sh = shared_config()

    # Invitation only: an admin named in the config, the invited, and nobody else.
    boss = K.sign_in!(kb, sh, "Campus", "u1"; email = "Boss@example.org", verified = true, name = "The Boss")
    @test K.user_roles(kb, boss) == ["Admin"] && K.user_permissions(kb, boss) == Set(K.PERMISSION_NAMES)
    @test_throws ErrorException K.sign_in!(kb, sh, "Campus", "u2"; email = "stranger@example.org", verified = true)
    K.invite!(kb, "student@example.org"; roles = ["Learner"], by = boss)
    student = K.sign_in!(kb, sh, "Campus", "u3"; email = "student@example.org", verified = true, name = "A Student")
    @test K.user_roles(kb, student) == ["Learner"] && only(K.invitations(kb)).accepted_at != ""
    @test K.sign_in!(kb, sh, "Campus", "u3") == student                       # the same sign-in, again
    # Work goes to people with accounts, by email or name, and to the agents; nobody else.
    @test K.assignee_id(kb, "A Student") == K.assignee_id(kb, "STUDENT@example.org") == "student@example.org"
    @test K.assignee_id(kb, "claude") == "agent:Claude" && K.assignee_id(kb, " ") == ""
    @test_throws "No one called aa" K.assignee_id(kb, "aa")
    # A second provider's sign-in with the same verified email joins the account; an unverified one does not.
    @test K.sign_in!(kb, sh, "GitHub", "g9"; email = "student@example.org", verified = true) == student
    @test_throws ErrorException K.sign_in!(kb, sh, "GitHub", "g10"; email = "student@example.org", verified = false)
    @test Set(only(filter(u -> u.id == student, K.users(kb))).sign_ins) == Set(["Campus", "GitHub"])
    # A name set here stays when a provider's sign-in brings another; an empty one is refused.
    K.set_name!(kb, student, "  Ada Lovelace ")
    K.sign_in!(kb, sh, "GitHub", "g9"; email = "student@example.org", verified = true, name = "ada-gh")
    @test only(filter(u -> u.id == student, K.users(kb))).name == "Ada Lovelace"
    @test_throws "can't be empty" K.set_name!(kb, student, " ")
    # Open sign-up gives the default role.
    open_sh = shared_config(sign_up = :open, default_role = "Reader")
    reader = K.sign_in!(kb, open_sh, "Campus", "u4"; email = "reader@example.org", verified = true)
    @test K.user_roles(kb, reader) == ["Reader"]
    @test_throws ErrorException K.invite!(kb, "not an email"; roles = ["Reader"])
    @test_throws ErrorException K.invite!(kb, "x@example.org"; roles = ["Nobody"])

    # Sessions: a secret for the cookie, which names the person until it ends or expires.
    s = K.start_session!(kb, student, sh)
    c = K.session_caller(kb, s)
    @test c.user_id == student && c.via == :session && K.can(c, "tutor") && !K.can(c, "paper.add")
    @test K.session_caller(kb, "made-up") === K.ANONYMOUS && !K.can(K.ANONYMOUS, "read")
    # Its use is written down at most once a minute, not on each request.
    seen() = K.scalar(kb, "SELECT last_seen FROM sessions WHERE token_hash = ?", (K.secret_hash(s),))
    recently = K.iso_in(K.Dates.Second(-30))
    K.execute!(kb, "UPDATE sessions SET last_seen = ?", (recently,))
    @test K.session_caller(kb, s).user_id == student && seen() == recently
    stale = K.iso_in(K.Dates.Minute(-2))
    K.execute!(kb, "UPDATE sessions SET last_seen = ?", (stale,))
    K.execute!(kb, "UPDATE users SET last_seen = ? WHERE id = ?", (stale, student))
    K.session_caller(kb, s)
    @test K.scalar(kb, "SELECT last_seen FROM users WHERE id = ?", (student,)) == seen() > recently
    K.execute!(kb, "UPDATE sessions SET expires_at = '2000-01-01T00:00:00Z'")
    @test K.session_caller(kb, s) === K.ANONYMOUS
    @test K.scalar(kb, "SELECT count(*) FROM sessions") == 0                   # an expired session is removed
    s = K.start_session!(kb, student, sh)
    K.set_disabled!(kb, student, true)
    @test K.session_caller(kb, s) === K.ANONYMOUS                              # a disabled account's sessions end
    @test_throws ErrorException K.sign_in!(kb, sh, "Campus", "u3")
    K.set_disabled!(kb, student, false)

    # Tokens: shown once, stored hashed, never wider than the person.
    t = K.create_token!(kb, student; name = "laptop", permissions = ["read", "tutor"])
    @test startswith(t.token, "zemi_") && K.scalar(kb, "SELECT count(*) FROM api_tokens WHERE token_hash = ?", (t.token,)) == 0
    c = K.token_caller(kb, t.token)
    @test c.via == :token && c.token_id == t.id && c.permissions == Set(["read", "tutor"])
    K.set_roles!(kb, student, ["Reader"])                                      # the person loses `tutor`, so does the token
    @test K.token_caller(kb, t.token).permissions == Set(["read"])
    K.set_roles!(kb, student, ["Learner"])
    @test only(K.tokens(kb; uid = student)).prefix == first(t.token, 10)
    @test_throws ErrorException K.revoke_token!(kb, t.id; uid = reader)        # not theirs
    K.revoke_token!(kb, t.id; uid = student)
    @test K.token_caller(kb, t.token) === K.ANONYMOUS && only(K.tokens(kb)).revoked
    @test_throws ErrorException K.create_token!(kb, student; name = "x", permissions = ["fly"])
    @test K.token_caller(kb, "zemi_unknown") === K.ANONYMOUS && K.token_caller(kb, "") === K.ANONYMOUS
    # A token issued under another prefix (by an earlier version, say) is found by its hash all the same.
    K.execute!(kb, "INSERT INTO api_tokens (user_id, name, token_hash, prefix, permissions, created_at) VALUES (?, 'old', ?, 'kbt_abcdef', '[\"read\"]', ?)",
               (student, K.secret_hash("kbt_abcdef123"), K.now_iso()))
    @test K.token_caller(kb, "kbt_abcdef123").user_id == student && K.token_caller(kb, "kbt_abcdef124") === K.ANONYMOUS

    # Roles can be changed and added; Admin stays.
    K.save_role!(kb, "Visitor"; description = "Looks", permissions = ["read"], quotas = Dict("tutor" => 2))
    @test any(r -> r.name == "Visitor" && r.quotas["tutor"] == 2, K.roles(kb))
    @test_throws ErrorException K.save_role!(kb, "Bad"; permissions = ["read", "everything"])
    @test_throws ErrorException K.delete_role!(kb, "Admin")

    # Quotas: the most any role allows, by the day; none for a role without a limit.
    learner = K.session_caller(kb, K.start_session!(kb, student, sh))
    @test K.quota_left(kb, learner, "notebook") == 3
    foreach(_ -> K.spend!(kb, learner, "notebook"), 1:3)
    @test K.quota_left(kb, learner, "notebook") == 0 && (try K.spend!(kb, learner, "notebook"); false catch; true end)
    @test K.quota_left(kb, K.session_caller(kb, K.start_session!(kb, reader, open_sh)), "tutor") == 0
    @test K.quota_left(kb, K.session_caller(kb, K.start_session!(kb, boss, sh)), "tutor") === nothing
    @test K.quota_left(kb, K.local_caller(kb), "tutor") === nothing

    # The audit log.
    K.audit!(kb, learner, "token.create"; target = "laptop", detail = Dict("permissions" => ["read"]))
    e = first(K.audit_log(kb))
    @test e.who == "student@example.org" && e.action == "token.create" && e.detail["permissions"] == ["read"]
    close(kb)
end

@zset "last seen in administration" begin
    kb = open_kb(temp_config())
    K.ensure_roles!(kb)
    sh = shared_config()
    admin = K.sign_in!(kb, sh, "Campus", "boss"; email = "boss@example.org", verified = true)
    member = K.add_test_account!(kb, "Member"; roles = ["Reader"])
    last_seen(id) = K.scalar(kb, "SELECT last_seen FROM users WHERE id = ?", (id,))
    # total_changes() belongs to the connection that performs the writes.
    writes() = lock(() -> K.scalar(kb, "SELECT total_changes()"), kb.lock)
    stale = K.iso_in(K.Dates.Minute(-5))
    recent = K.iso_in(K.Dates.Second(-20))

    @test ismissing(last_seen(admin))
    session = K.start_session!(kb, admin, sh)
    hash = K.secret_hash(session)
    session_seen() = K.scalar(kb, "SELECT last_seen FROM sessions WHERE token_hash = ?", (hash,))
    @test last_seen(admin) == session_seen() > recent

    K.view_as!(kb, session, member; caller = K.session_caller(kb, session))
    K.execute!(kb, "UPDATE sessions SET last_seen = ? WHERE token_hash = ?", (stale, hash))
    K.execute!(kb, "UPDATE users SET last_seen = ? WHERE id = ?", (stale, admin))
    viewing = K.session_caller(kb, session)
    @test viewing.user_id == member && viewing.admin == admin
    @test last_seen(admin) == session_seen() > stale
    @test ismissing(last_seen(member))
    before = writes()
    K.session_caller(kb, session)
    @test writes() == before

    t = K.create_token!(kb, admin; name = "client")
    token_seen() = K.scalar(kb, "SELECT last_used FROM api_tokens WHERE id = ?", (t.id,))
    # First token use is recorded even when another credential recently updated the person.
    K.execute!(kb, "UPDATE users SET last_seen = ? WHERE id = ?", (recent, admin))
    @test ismissing(token_seen())
    @test K.token_caller(kb, t.token).user_id == admin
    @test token_seen() > recent && last_seen(admin) == recent

    K.execute!(kb, "UPDATE api_tokens SET last_used = ? WHERE id = ?", (stale, t.id))
    K.execute!(kb, "UPDATE users SET last_seen = ? WHERE id = ?", (stale, admin))
    @test K.token_caller(kb, t.token; mcp = true).user_id == admin
    @test last_seen(admin) == token_seen() > stale
    before = writes()
    K.token_caller(kb, t.token; mcp = true)
    K.session_caller(kb, session)
    @test writes() == before
    close(kb)
end

@zset "signing in" begin
    HTTP, JSON = K.HTTP, K.JSON
    port = 19000 + rand(0:999)
    base = "http://127.0.0.1:$port"
    codes = Dict{String,Any}()          # code => what the provider was asked, as the browser would carry it
    unverified = Ref(false)             # the provider gives the email without saying whether it is verified
    bare_iss = Ref(false)               # the ID token names its issuer without the scheme
    secret_file = tempname(); write(secret_file, "s3cret\n")
    form(req) = Dict(HTTP.queryparams(String(req.body)))
    jsonr(x; status = 200) = HTTP.Response(status, ["Content-Type" => "application/json"], JSON.json(x))
    server = HTTP.serve!("127.0.0.1", port) do req
        path = HTTP.URI(req.target).path
        if path == "/.well-known/openid-configuration"
            jsonr(Dict("issuer" => base, "authorization_endpoint" => "$base/authorize", "token_endpoint" => "$base/token",
                       "userinfo_endpoint" => "$base/userinfo"))
        elseif path == "/token"
            f = form(req)
            c = get(codes, f["code"], nothing)
            c === nothing && return jsonr(Dict("error" => "invalid_grant"); status = 400)
            delete!(codes, f["code"])
            f["client_secret"] == "s3cret" || return jsonr(Dict("error" => "invalid_client"); status = 401)
            K.base64url(K.sha256(f["code_verifier"])) == c["code_challenge"] || return jsonr(Dict("error" => "invalid_grant"); status = 400)
            claims = Dict("iss" => bare_iss[] ? "127.0.0.1:$port" : base, "aud" => "kb-client", "exp" => time() + 300, "nonce" => get(c, "nonce_override", c["nonce"]),
                          "sub" => "cl-42", "name" => "Una Ames")
            jsonr(Dict("access_token" => "at", "id_token" => "e30." * K.base64url(Vector{UInt8}(JSON.json(claims))) * ".sig"))
        elseif path == "/userinfo"
            jsonr(unverified[] ? Dict("email" => "una@example.edu") : Dict("email" => "una@example.edu", "email_verified" => true))
        elseif path == "/gh/token"
            f = form(req)
            haskey(codes, f["code"]) ? (delete!(codes, f["code"]); jsonr(Dict("access_token" => "gh"))) : jsonr(Dict("error" => "bad_verification_code"))
        elseif path == "/gh/api/user"
            jsonr(Dict("id" => 7, "login" => "octo", "name" => nothing))
        elseif path == "/gh/api/user/emails"
            jsonr([Dict("email" => "octo@users.noreply.github.com", "primary" => false, "verified" => true),
                   Dict("email" => "una@example.edu", "primary" => true, "verified" => true)])
        else
            HTTP.Response(404)
        end
    end
    saved = K.GITHUB[]
    K.GITHUB[] = (authorize = "$base/gh/authorize", token = "$base/gh/token", api = "$base/gh/api")
    try
        sh = shared_config(providers = [
            K.Provider(name = "Campus Login", kind = :oidc, issuer = base, client_id = "kb-client", client_secret = "file:$secret_file"),
            K.Provider(name = "GitHub", kind = :github, client_id = "gh-client", client_secret = "file:$secret_file")])
        K.validate(Config(; shared = sh))
        @test_throws ErrorException K.validate(Config(; shared = shared_config(providers = [K.Provider(name = "X", kind = :oidc, client_id = "c")])))
        kb = open_kb(temp_config(shared = sh))
        K.ensure_roles!(kb)
        K.invite!(kb, "una@example.edu"; roles = ["Curator"])

        # The provider's side of the browser's round trip: it signs the person in and sends them back with a code.
        function visit(url; nonce_override = nothing)
            u = HTTP.URI(url)
            q = Dict(HTTP.queryparams(u))
            code = K.new_secret()
            codes[code] = nonce_override === nothing ? q : merge(q, Dict("nonce_override" => nonce_override))
            return (; q, back = Dict("code" => code, "state" => q["state"]))
        end

        # An email the provider does not say is verified signs nobody in, unless the config says the
        # provider's emails are its own records of people.
        unverified[] = true
        v = visit(K.begin_sign_in(sh, "campus-login"; browser = "b1"))
        @test_throws "no verified email" K.finish_sign_in(kb, sh, "campus-login", v.back; browser = "b1")
        unverified[] = false
        @test K.shared_config(Dict("providers" => [Dict("name" => "C", "email_verified" => true)])).providers[1].email_verified
        @test !K.shared_config(Dict("providers" => [Dict("name" => "C")])).providers[1].email_verified

        # Each sign-in is bound to the browser that starts it, by a secret in its cookie.
        url = K.begin_sign_in(sh, "campus-login"; return_to = "/kb/papers/x", browser = "b1")
        v = visit(url)
        @test startswith(url, "$base/authorize?") && v.q["redirect_uri"] == "http://127.0.0.1:8800/auth/callback/campus-login"
        @test v.q["code_challenge_method"] == "S256" && v.q["scope"] == "openid email profile"
        r = K.finish_sign_in(kb, sh, "campus-login", v.back; browser = "b1")
        @test r.return_to == "/kb/papers/x" && K.user_roles(kb, r.user_id) == ["Curator"]
        @test only(K.users(kb)).name == "Una Ames"
        @test_throws ErrorException K.finish_sign_in(kb, sh, "campus-login", v.back; browser = "b1")   # a state is used once
        # Another browser cannot finish it, so nobody is signed in as someone who started a sign-in.
        v = visit(K.begin_sign_in(sh, "campus-login"; browser = "b1"))
        @test_throws "another browser" K.finish_sign_in(kb, sh, "campus-login", v.back; browser = "b2")
        v = visit(K.begin_sign_in(sh, "campus-login"; browser = "b1"))
        @test_throws "another browser" K.finish_sign_in(kb, sh, "campus-login", v.back)

        # An ID token that does not answer this sign-in is refused.
        v = visit(K.begin_sign_in(sh, "campus-login"; browser = "b1"); nonce_override = "another")
        @test_throws ErrorException K.finish_sign_in(kb, sh, "campus-login", v.back; browser = "b1")
        # A return address on another site is not followed, however it is spelled.
        for to in ("//evil.example", "/\t/evil.example", "/\\evil.example", "/ /evil.example")
            @test Dict(HTTP.queryparams(HTTP.URI(K.begin_sign_in(sh, "campus-login"; return_to = to)))) |> q ->
                  K.PENDING[q["state"]].return_to == "/"
        end
        @test_throws ErrorException K.finish_sign_in(kb, sh, "campus-login", Dict("error" => "access_denied"))

        # GitHub: its verified primary email finds the same account.
        v = visit(K.begin_sign_in(sh, "github"; browser = "b1"))
        @test startswith(K.begin_sign_in(sh, "github"), "$base/gh/authorize?") && v.q["scope"] == "read:user user:email"
        @test K.finish_sign_in(kb, sh, "github", v.back; browser = "b1").user_id == only(K.users(kb)).id
        @test Set(only(K.users(kb)).sign_ins) == Set(["Campus Login", "GitHub"])

        # An issuer named without its scheme (as Google does in some tokens) is the same issuer.
        bare_iss[] = true
        v = visit(K.begin_sign_in(sh, "campus-login"; browser = "b1"))
        @test K.finish_sign_in(kb, sh, "campus-login", v.back; browser = "b1").user_id == only(K.users(kb)).id
        bare_iss[] = false
        @test K.issued_by("accounts.google.com", "https://accounts.google.com")
        @test K.issued_by("https://accounts.google.com/", "https://accounts.google.com")
        @test !K.issued_by("evil.example/accounts.google.com", "https://accounts.google.com")
        @test !K.issued_by("http://accounts.google.com", "https://accounts.google.com")

        # Finishing from the address the provider sent the browser to, pasted in, in the same browser.
        v = visit(K.begin_sign_in(sh, "campus-login"; browser = "b1"))
        pasted = "https://kb.example.org/auth/callback/campus-login?" * HTTP.escapeuri(v.back)
        @test_throws "another browser" K.finish_pasted_sign_in(kb, sh, pasted; browser = "b2")
        v = visit(K.begin_sign_in(sh, "campus-login"; browser = "b1"))
        pasted = "https://kb.example.org/auth/callback/campus-login?" * HTTP.escapeuri(v.back)
        @test K.finish_pasted_sign_in(kb, sh, pasted; browser = "b1").user_id == only(K.users(kb)).id
        @test_throws ErrorException K.finish_pasted_sign_in(kb, sh, "https://kb.example.org/elsewhere?code=1")
        close(kb)
    finally
        K.GITHUB[] = saved
        close(server)
    end
end

@zset "privacy page" begin
    HTTP = K.HTTP
    sh = shared_config(providers = [K.Provider(name = "GitHub", kind = :github, client_id = "c"),
                                    K.Provider(name = "Google", issuer = "https://accounts.google.com", client_id = "g")])
    kb = open_kb(temp_config(; shared = sh, contact = "ada@example.org"))
    get(target) = K.respond_service(kb, HTTP.Request("GET", target); shared = true)
    # Shown to anyone, as providers link to it before anyone signs in; other pages still ask for one.
    r = get("/privacy")
    page = String(r.body)
    @test r.status == 200 && occursin("GitHub or Google", page) && occursin("mailto:ada@example.org", page)
    @test get("/").status == 302
    @test occursin("href=\"/privacy\"", K.sign_in_page(sh))
    close(kb)
    kb = open_kb(temp_config(; shared = sh))
    @test occursin("the group's admins", String(get("/privacy").body))
    close(kb)
end

@zset "permissions on the API" begin
    HTTP, JSON = K.HTTP, K.JSON
    kb = open_kb(temp_config())
    K.ensure_roles!(kb)
    sh = shared_config(sign_up = :open, default_role = "Reader")
    caller(email, roles) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true);
                            K.set_roles!(kb, uid, roles); K.session_caller(kb, K.start_session!(kb, uid, sh)))
    reader, learner, other = caller("r@x.org", ["Reader"]), caller("l@x.org", ["Learner"]), caller("o@x.org", ["Learner"])
    call(c, method, target, body = nothing) = (r = K.handle(kb, HTTP.Request(method, target, ["Content-Type" => "application/json"],
                                                                             body === nothing ? UInt8[] : JSON.json(body)), c);
                                               (r.status, JSON.parse(String(r.body))))
    add_papers!(kb, ["2609.00001"])

    @test call(K.ANONYMOUS, "GET", "/api/status")[1] == 401
    s, me = call(reader, "GET", "/api/status")
    @test s == 200 && sort(me["me"]["permissions"]) == ["library", "read", "tasks.view"] && me["me"]["quotas"]["tutor"] == 0
    # A reader sees the boards and changes nothing on them.
    @test call(reader, "GET", "/api/projects")[1] == 200
    @test call(reader, "POST", "/api/tasks", Dict("project" => "X", "title" => "t"))[1] == 403
    @test call(reader, "POST", "/api/tasks/X-1/delete", Dict())[1] == 403
    @test call(reader, "POST", "/api/documents", Dict("arxiv" => "2609.00002"))[1] == 403
    @test call(reader, "GET", "/api/documents")[1] == 403 && call(reader, "GET", "/api/jobs")[1] == 403
    @test call(reader, "GET", "/api/documents?state=mine")[1] == 200                              # their own library
    # One job is its starter's to follow, which needs no more than reading.
    @test K.find_route("GET", ["api", "jobs", "j3"])[1].need == "read"
    @test call(K.local_caller(kb), "GET", "/api/documents")[1] == 200

    # Conversations are their owner's alone.
    for (id, owner) in (("cmine", learner.user_id), ("ctheirs", other.user_id))
        K.execute!(kb, "INSERT INTO chats (id, doc_id, title, started_at, updated_at, user_id) VALUES (?, '2609.00001', 't', 'x', 'x', ?)", (id, owner))
    end
    @test [c["id"] for c in call(learner, "GET", "/api/chats/2609.00001")[2]] == ["cmine"]
    @test call(learner, "GET", "/api/chat/ctheirs")[1] == 404 && call(learner, "GET", "/api/chat/ctheirs/files/x.svg")[1] == 404
    @test call(learner, "POST", "/api/chat", Dict("paper" => "2609.00001", "message" => "hi", "chat" => "ctheirs"))[1] == 404
    @test length(call(K.local_caller(kb), "GET", "/api/chats/2609.00001")[2]) == 2       # run for one person: all of them
    # A paper the knowledge base does not have is added only by someone who may add papers.
    for (route, field) in (("/api/chat", "paper"), ("/api/notebook", "id"))
        s, r = call(learner, "POST", route, Dict(field => "2609.09999", "message" => "hi"))
        @test s == 403 && occursin("paper.add", r["error"]) && ismissing(K.paper_id(kb, "2609.09999"))
    end

    # A quota spent is refused before any agent starts, and the log keeps what was done, not what was said.
    K.execute!(kb, "INSERT INTO usage (user_id, day, kind, n) VALUES (?, ?, 'tutor', 60)", (learner.user_id, K.utc_today()))
    s, r = call(learner, "POST", "/api/chat", Dict("paper" => "2609.00001", "message" => "a private question", "profile" => "secret"))
    @test s == 400 && occursin("limit", r["error"])
    e = first(K.audit_log(kb))
    @test e.action == "chat" && e.who == "l@x.org" && e.detail["paper"] == "2609.00001" && e.detail["status"] == 400
    @test !haskey(e.detail, "message") && !haskey(e.detail, "profile")
    # A board's presence and pen change nothing, so they are not in the log.
    @test call(reader, "POST", "/api/presence", Dict("mode" => "present"))[1] == 200
    call(reader, "POST", "/api/ink", Dict("project" => "", "stroke" => "s", "points" => "[]"))
    @test first(K.audit_log(kb)).action == "chat"
    close(kb)
end

@zset "project files" begin
    HTTP, JSON = K.HTTP, K.JSON
    kb = open_kb(temp_config())
    K.ensure_roles!(kb)
    sh = shared_config(sign_up = :open, default_role = "Reader")
    account(email, roles) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, roles); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    send(uid, method, target, body = UInt8[]) = (r = K.handle(kb, HTTP.Request(method, target, ["Content-Type" => "application/json"], body), as(uid));
                                                 (r.status, String(r.body)))
    post(uid, target, d) = send(uid, "POST", target, Vector{UInt8}(JSON.json(d)))
    boss, ada, bea = account("boss@example.org", ["Admin"]), account("ada@x.org", ["Curator"]), account("bea@x.org", ["Curator"])
    @test first(post(ada, "/api/projects", Dict("name" => "Ada's", "key" => "AA"))) == 200
    @test first(post(bea, "/api/projects", Dict("name" => "Bea's", "key" => "BB"))) == 200
    # A file attached in a project is that project's: its members have it, and to anyone else it is no file.
    status, body = send(ada, "POST", "/api/media?name=scan.png&project=AA", UInt8[1, 2, 3])
    address = JSON.parse(body)["address"]
    fetched(uid) = first(send(uid, "GET", "/api/" * address))
    @test status == 200 && fetched(ada) == 200 && fetched(boss) == 200 && fetched(bea) == 404
    @test first(send(bea, "POST", "/api/media?name=x.png&project=AA", UInt8[4])) == 404       # nor attached in it by others
    # Text in another project can't use it, unless its writer has the file: then it is that project's too.
    @test first(post(bea, "/api/tasks", Dict("project" => "BB", "title" => "Look", "body" => "![scan]($address)"))) == 403
    K.set_member!(kb, "BB", "ada@x.org", "contributor"; by = "bea@x.org")
    @test first(post(ada, "/api/tasks", Dict("project" => "BB", "title" => "Look", "body" => "![scan]($address)"))) == 200
    @test fetched(bea) == 200
    # A file attached in no project is its uploader's until text in a project uses it.
    _, loose = send(ada, "POST", "/api/media?name=draft.png", UInt8[9, 9])
    loose = JSON.parse(loose)["address"]
    @test first(send(ada, "GET", "/api/" * loose)) == 200 && first(send(bea, "GET", "/api/" * loose)) == 404
    # A paper's page shows the libraries of the projects the reader sees that hold it.
    add_papers!(kb, ["2609.00001"])
    @test first(post(bea, "/api/projects/AA/library", Dict("source" => "@[2609.00001](paper:2609.00001)"))) == 404
    status, body = post(ada, "/api/projects/AA/library", Dict("source" => "@[2609.00001](paper:2609.00001)", "why" => "Its method."))
    @test status == 200 && only(JSON.parse(body))["status"] == "kept"
    holding(uid) = Dict(p["key"] => p["library"] for p in JSON.parse(last(send(uid, "GET", "/api/projects?kind=paper&target=2609.00001")))["projects"])
    @test holding(ada)["AA"]["why"] == "Its method." && holding(ada)["BB"] === nothing
    @test !haskey(holding(bea), "AA")
    close(kb)
end

@zset "uploading a file from another machine" begin
    HTTP = K.HTTP
    kb = open_kb(temp_config())
    rowan, bot = K.person("Rowan"), K.agent("Claude for Rowan")
    K.create_project!(kb, "Edge"; key = "ED", by = rowan)
    t = K.create_task!(kb, "ED", "Plot the tide gauges"; by = rowan)
    put(token, bytes) = (r = K.respond_service(kb, HTTP.Request("PUT", "/api/media/upload/$token", [], bytes); shared = true);
                         (r.status, String(r.body)))
    png = UInt8[0x89, 0x50, 0x4e, 0x47, 1, 2, 3]
    address = "media/$(bytes2hex(K.sha256(png)))/fig.png"
    # The link takes the file once, with no other credential, and answers with what to write.
    token = K.upload_link!(t, "ED"; name = "fig.png", caption = "The tide gauge", by = bot)
    status, said = put(token, png)
    @test status == 200 && occursin(address, said) && occursin("![The tide gauge]($address)", said)
    @test last(K.task(kb, t).activity).text == "The tide gauge\n\n![The tide gauge]($address)" && last(K.task(kb, t).activity).who == bot.name
    @test first(put(token, png)) == 404                                                        # used
    # For a finding, kept as the project's, not posted; the same bytes are kept once.
    status, said = put(K.upload_link!("ED-F1", "ED"; name = "fig.png", by = bot), png)
    @test status == 200 && occursin(address, said) && !occursin("Posted", said)
    @test K.scalar(kb, "SELECT count(*) FROM media") == 1
    # A link expires; a file of a type not kept here is refused when the link is asked for.
    late = K.upload_link!(t, "ED"; name = "data.csv", by = bot)
    lock(K.UPLOADS_LOCK) do
        u = K.UPLOADS[late]
        K.UPLOADS[late] = K.Upload(u.by, u.user, u.ref, u.project, u.name, u.caption, u.post, K.now(K.UTC) - K.Minute(1))
    end
    @test first(put(late, UInt8[1])) == 410
    @test_throws "a file here is one of" K.upload_link!(t, "ED"; name = "tool.exe", by = bot)
    @test K.respond_service(kb, HTTP.Request("GET", "/api/media/upload/$token"); shared = true).status == 405
    close(kb)
end

@zset "who is using the service" begin
    HTTP, JSON = K.HTTP, K.JSON
    kb = open_kb(temp_config())
    K.ensure_roles!(kb)
    sh = shared_config(sign_up = :open, default_role = "Reader")
    account(email, roles) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, roles); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    get_(uid, target) = (r = K.handle(kb, HTTP.Request("GET", target), as(uid)); (r.status, String(r.body)))
    empty!(K.PRESENCE)
    boss, ada, bea = account("boss@example.org", ["Admin"]), account("ada@x.org", ["Curator"]), account("bea@x.org", ["Reader"])
    @test K.activity().quiet && isempty(K.activity().people)
    # A page polling by itself is open; anything else its person asks for is them acting.
    get_(bea, "/api/status")
    a = K.activity()
    @test !a.quiet && only(a.people).open && !only(a.people).active
    get_(ada, "/api/projects")
    a = K.activity()
    @test first(a.people).email == "ada@x.org" && first(a.people).active && first(a.people).what == "GET /api/projects"
    # Later, both are idle: the service is quiet, and still lists them.
    later = K.now(K.UTC) + K.Minute(K.ACTIVE_MINUTES + 1)
    @test K.activity(; at = later).quiet && length(K.activity(; at = later).people) == 2
    # Agents' tool calls count, through MCP; what runs counts too.
    K.seen!(as(bea), "task_note", "MCP")
    @test occursin("task_note through the MCP", K.format_activity())
    K.doing!("chat-1", "")
    @test any(r -> occursin("tutor answering in conversation chat-1", r), K.activity(; at = later).running) && !K.activity(; at = later).quiet
    K.doing!("chat-1", nothing)
    # Those who look after the service see it on the operations page.
    status, body = get_(boss, "/api/ops")
    @test status == 200 && Set(p["email"] for p in JSON.parse(body)["activity"]["people"]) ⊇ Set(["ada@x.org", "bea@x.org"])
    @test first(get_(bea, "/api/ops")) == 403
    empty!(K.PRESENCE)
    close(kb)
end

@zset "a paper's PDF, where its text may be read" begin
    HTTP = K.HTTP
    kb = open_kb(temp_config())
    K.ensure_roles!(kb)
    sh = shared_config(sign_up = :open, default_role = "Reader")
    id = "doc-0123456789"
    K.execute!(kb, "INSERT INTO papers (doc_id, title, added_at) VALUES (?, 'Reef patches', ?)", (id, K.now_iso()))
    path = joinpath(K.pdf_dir(kb.config), K.pdf_filename(id, ""))
    write(path, "%PDF-1.4 reefs")
    K.execute!(kb, "INSERT INTO files VALUES (?, ?, 'x', 14, ?)", (K.paper_id(kb, id), path, K.now_iso()))
    rowan = K.sign_in!(kb, sh, "Campus", "r1"; email = "rowan@x.org", verified = true)
    K.set_roles!(kb, rowan, ["Learner"])
    status(c, target) = K.handle(kb, HTTP.Request("GET", target), c).status
    callers = [K.ANONYMOUS, K.session_caller(kb, K.start_session!(kb, rowan, sh)),
               K.token_caller(kb, K.create_token!(kb, rowan; name = "tutor only", permissions = ["tutor"]).token)]
    text = [status(c, "/api/paper-text?id=$id&section=1") for c in callers]
    @test text == [401, 200, 403]
    @test [status(c, "/api/pdf/$id") for c in callers] == text
    close(kb)
end

@zset "project access" begin
    HTTP, JSON = K.HTTP, K.JSON
    kb = open_kb(temp_config())
    K.ensure_roles!(kb)
    sh = shared_config(sign_up = :open, default_role = "Reader")
    account(email, roles) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, roles); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    call(uid, method, target, body = nothing) = (r = K.handle(kb, HTTP.Request(method, target, ["Content-Type" => "application/json"],
                                                                                body === nothing ? UInt8[] : JSON.json(body)), as(uid));
                                                  (r.status, JSON.parse(String(r.body))))
    boss, maker, other = account("boss@example.org", ["Admin"]), account("m@x.org", ["Curator"]), account("o@x.org", ["Curator"])
    reader = account("r@x.org", ["Reader"])

    # Those whose roles allow it create projects and own them; to anyone else a project is no project.
    @test call(reader, "POST", "/api/projects", Dict("name" => "Not mine", "key" => "NM"))[1] == 403
    @test call(maker, "POST", "/api/projects", Dict("name" => "Mine", "key" => "MN"))[1] == 200
    @test [(m.email, m.role) for m in K.members(kb, "MN")] == [("m@x.org", "maintainer")]
    @test call(other, "GET", "/api/projects/MN")[1] == 404
    @test !any(p -> p["key"] == "MN", call(other, "GET", "/api/projects")[2]["projects"])
    @test call(boss, "GET", "/api/projects/MN")[1] == 200                       # an admin reaches every project
    @test call(maker, "POST", "/api/tasks", Dict("project" => "MN", "title" => "Calibrate the probe"))[2]["ref"] == "MN-1"
    @test call(other, "POST", "/api/tasks", Dict("project" => "MN", "title" => "Sneak in"))[1] == 404
    @test call(other, "GET", "/api/tasks/MN-1")[1] == 404 && call(other, "POST", "/api/tasks/MN-1/notes", Dict("text" => "hi"))[1] == 404
    @test isempty(call(other, "GET", "/api/tasks/search?q=probe")[2])               # nor found by search
    @test call(other, "GET", "/api/tasks?project=MN")[1] == 404                        # nor listed
    @test [(t["ref"], t["page"]) for t in call(maker, "GET", "/api/tasks?project=MN")[2]] == [("MN-1", K.ref_link(kb.config, "MN-1"))]
    @test !any(t -> t["ref"] == "MN-1", call(other, "GET", "/api/tasks/waiting")[2]["mine"])

    # Roles: a viewer looks, a contributor changes work, a maintainer manages the project; admins manage its members.
    K.set_member!(kb, "MN", "o@x.org", "viewer"; by = "m@x.org")
    @test call(other, "GET", "/api/tasks/MN-1")[1] == 200
    @test call(other, "POST", "/api/tasks/MN-1/notes", Dict("text" => "hi"))[1] == 403
    @test call(other, "POST", "/api/projects/MN/members", Dict("who" => "o@x.org", "role" => "contributor"))[1] == 403
    @test call(maker, "POST", "/api/projects/MN/members", Dict("who" => "o@x.org", "role" => "contributor"))[1] == 200   # its owner
    @test call(other, "POST", "/api/tasks/MN-1/notes", Dict("text" => "hi"))[1] == 200
    @test call(other, "POST", "/api/projects/MN", Dict("description" => "Ours"))[1] == 403
    @test call(maker, "GET", "/api/projects/MN/members")[2][1]["role"] == "maintainer"
    @test_throws "owner stays a maintainer" K.set_member!(kb, "MN", "m@x.org", "viewer")
    K.set_member!(kb, "MN", other, "maintainer")                                    # a maintainer, not its owner, does not
    @test call(other, "POST", "/api/projects/MN/members", Dict("who" => "r@x.org", "role" => "viewer"))[1] == 403
    @test call(boss, "POST", "/api/projects/MN/members", Dict("who" => "r@x.org", "role" => "viewer"))[1] == 200   # an admin does
    @test call(other, "POST", "/api/projects/MN/delete", Dict())[1] == 403
    @test call(maker, "GET", "/api/projects/MN")[2]["manages_members"] && !call(other, "GET", "/api/projects/MN")[2]["manages_members"]
    @test call(maker, "GET", "/api/tasks/people")[1] == 200 && call(other, "GET", "/api/tasks/people?project=MN")[1] == 200
    K.set_member!(kb, "MN", other, "contributor")
    @test call(maker, "POST", "/api/projects", Dict("name" => "Scratch", "key" => "SC"))[1] == 200
    @test call(maker, "POST", "/api/projects/SC/delete", Dict())[1] == 200 && call(maker, "GET", "/api/projects/SC")[1] == 404
    K.set_member!(kb, "MN", "r@x.org", "contributor")                            # without tasks.edit, a Reader still only looks
    @test K.project_access(kb, as(reader), "MN") == K.VIEW

    # Work goes to the project's people: members, those who reach every project, and the agents.
    @test Set(p.id for p in K.people(kb; project = "MN")) == Set(["boss@example.org", "m@x.org", "o@x.org", "r@x.org", K.AGENT_ASSIGNEE])
    K.create_project!(kb, "Other"; key = "OT", owner = boss, by = K.person("boss"))
    @test_throws "No one called o@x.org" K.create_task!(kb, "OT", "Theirs"; assignee = "o@x.org", by = K.person("boss"))

    # A token reaches its person's projects, and when made for some of them, only those.
    t = K.create_token!(kb, boss; name = "for MN", projects = ["mn"])
    @test K.project_access(kb, K.token_caller(kb, t.token), "MN") == K.MAINTAIN
    @test K.project_access(kb, K.token_caller(kb, t.token), "OT") == K.NO_ACCESS
    @test only(K.tokens(kb; uid = boss)).projects == ["MN"]
    @test K.project_access(kb, K.token_caller(kb, K.create_token!(kb, other; name = "all mine").token), "OT") == K.NO_ACCESS
    @test_throws "No project ZZ" K.create_token!(kb, boss; name = "bad", projects = ["ZZ"])

    # Search suggestions count visible tasks and findings before taking the first five.
    tr = K.create_task!(kb, "MN", "Reef survey"; by = K.person("boss"))
    fr = K.create_finding!(kb, "MN", "Reef finding"; by = K.person("boss"))
    for i in 1:6
        K.create_task!(kb, "OT", "Reef survey $i"; by = K.person("boss"))
        K.create_finding!(kb, "OT", "Reef finding $i"; by = K.person("boss"))
    end
    K.execute!(kb, "UPDATE tasks SET updated_at = '2099' WHERE project_id = ?", (K.project_id(kb, "OT"),))
    K.execute!(kb, "UPDATE findings SET updated_at = '2099' WHERE project_id = ?", (K.project_id(kb, "OT"),))
    matches = call(reader, "GET", "/api/tasks/references?q=reef")[2]
    @test [r["target"] for r in matches if r["kind"] == "task"] == [tr]
    @test [r["target"] for r in matches if r["kind"] == "finding"] == [fr]

    # Shareable workspace searches include the activity item containing the words.
    K.note_task!(kb, tr, "MathInterchange weekly meeting"; by = K.person("boss"))
    K.note_task!(kb, "OT-1", "MathInterchange workshop"; by = K.person("boss"))
    for view in ("suggestions", "results")
        target = "/api/search?view=$view&q=MathInterchange&kinds=task&layers=none"
        data = call(reader, "GET", target)[2]
        item = only(data["tasks"])
        @test item["ref"] == tr && only(item["matches"])["event"] > 0
        @test call(boss, "GET", target * "&project=MN")[2]["tasks"] == [item]
        @test call(reader, "GET", target * "&project=OT")[1] == 404
        @test isempty(data["hits"])
    end

    # The board learns what one may do in a project; an invitation can name projects to join.
    @test call(maker, "GET", "/api/projects/MN")[2]["access"] == "maintainer" && call(other, "GET", "/api/projects/MN")[2]["access"] == "contributor"
    K.invite!(kb, "new@x.org"; roles = ["Curator"], projects = Dict("mn" => "contributor"))
    @test only(i for i in K.invitations(kb) if i.email == "new@x.org").projects == Dict("MN" => "contributor")
    newcomer = K.sign_in!(kb, sh, "Campus", "n1"; email = "new@x.org", verified = true)
    @test only(m.role for m in K.members(kb, "MN") if m.email == "new@x.org") == "contributor"
    @test_throws "No project ZZ" K.invite!(kb, "x@x.org"; roles = ["Reader"], projects = Dict("ZZ" => "viewer"))
    @test_throws "A member is a" K.invite!(kb, "x@x.org"; roles = ["Reader"], projects = Dict("MN" => "owner"))

    # An admin views the service as someone, a test account say, with exactly their rights, and goes back.
    sid = K.start_session!(kb, boss, sh)
    tester = K.add_test_account!(kb, "Test Reader"; roles = ["Reader"])
    @test_throws "already an account" K.add_test_account!(kb, "test reader"; roles = ["Reader"])
    K.view_as!(kb, sid, tester; caller = K.session_caller(kb, sid))
    c = K.session_caller(kb, sid)
    @test c.email == "test-reader@example.test" && c.admin == boss && !K.can(c, "users.manage")
    @test K.project_access(kb, c, "MN") == K.NO_ACCESS
    me = JSON.parse(String(K.handle(kb, HTTP.Request("GET", "/api/me"), c).body))
    @test me["admin"] == "boss@example.org" && me["email"] == "test-reader@example.test"
    K.audit!(kb, c, "try")
    @test first(K.audit_log(kb)).who == "boss@example.org as test-reader@example.test"
    # Viewing as someone makes no tokens of theirs.
    minted = K.handle(kb, HTTP.Request("POST", "/api/me/tokens", ["Content-Type" => "application/json"], JSON.json(Dict("name" => "x"))), c)
    @test minted.status >= 400 && occursin("viewing as someone", String(minted.body))
    back = K.handle(kb, HTTP.Request("POST", "/api/me/view-as", ["Content-Type" => "application/json", "Cookie" => "kb_session=$sid"],
                                     JSON.json(Dict("user_id" => nothing))), c)
    @test back.status == 200 && K.session_caller(kb, sid).email == "boss@example.org"
    osid = K.start_session!(kb, other, sh)
    @test_throws "Not permitted" K.view_as!(kb, osid, tester; caller = K.session_caller(kb, osid))
    close(kb)
end

@zset "codebase access" begin
    HTTP, JSON = K.HTTP, K.JSON
    sh = shared_config(sign_up = :open, default_role = "Reader")
    kb = open_kb(temp_config(shared = sh, layers = Layer[]))
    K.ensure_roles!(kb)
    account(email, roles) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, roles); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    call(uid, method, target, body = nothing) = (r = K.handle(kb, HTTP.Request(method, target, ["Content-Type" => "application/json"],
                                                                                body === nothing ? UInt8[] : JSON.json(body)), as(uid));
                                                  (r.status, JSON.parse(String(r.body))))
    boss, ada, bea, rowan = account("boss@example.org", ["Admin"]), account("ada@x.org", ["Learner"]), account("bea@x.org", ["Learner"]),
                            account("rowan@x.org", ["Curator"])
    src = mktempdir()
    write(mkpath(joinpath(src, "src")) * "/Tide.jl", "\"Predict the tide.\"\ntide(t) = sin(t)\n")
    write(joinpath(src, "src", "notes.jl"), "#%% md id=intro\n@md\"\"\"\n# Tides\n\"\"\"\n#%% code id=run\ntide(1)\n")
    id = K.add_codebase!(kb, src; name = "Tide")
    K.parse_code!(kb, id)
    K.create_project!(kb, "Tides"; key = "TD", codebase = id, owner = ada, by = K.person("Ada"))
    K.create_project!(kb, "Other"; key = "OT", owner = bea, by = K.person("Bea"))
    saved = K._KB[]
    try
        # Open, as a codebase starts unless its repository is private, it is every reader's.
        @test K.scalar(kb, "SELECT access FROM papers WHERE doc_id = ?", (id,)) == "open" && K.document_visible(kb, as(bea), id)
        # Those who manage documents open it only to the members of its projects.
        @test call(bea, "POST", "/api/documents/$id/access", Dict("access" => "projects"))[1] == 403
        @test call(rowan, "POST", "/api/documents/$id/access", Dict("access" => "everyone"))[1] == 400
        @test call(rowan, "POST", "/api/documents/code-none/access", Dict("access" => "projects"))[1] == 404
        @test call(rowan, "POST", "/api/documents/$id/access", Dict("access" => "projects")) == (200, Dict("id" => id, "access" => "projects"))
        @test K.document_visible(kb, as(ada), id) && !K.document_visible(kb, as(bea), id) && !K.document_visible(kb, as(rowan), id)
        @test K.document_visible(kb, as(boss), id) && K.document_visible(kb, K.local_caller(kb), id)    # projects.all; run for one person
        @test K.hidden_documents(kb, as(bea)) == Set([id]) && isempty(K.hidden_documents(kb, as(ada)))

        # To anyone else it is none: not listed, not found, not read.
        listed(uid, target) = [x["id"] for x in call(uid, "GET", target)[2]]
        @test listed(ada, "/api/codebases") == [id] && only(call(ada, "GET", "/api/codebases")[2])["access"] == "projects"
        @test isempty(listed(bea, "/api/codebases")) && isempty(listed(bea, "/api/tasks/codebases")) && listed(ada, "/api/tasks/codebases") == [id]
        # The recent documents of a kind, as the Knowledge base page lists them while its search is set to it.
        @test listed(ada, "/api/recent?kind=code") == [id] && isempty(listed(bea, "/api/recent?kind=code"))
        @test call(ada, "GET", "/api/recent?kind=nothing-such")[1] == 400
        @test only(call(rowan, "GET", "/api/documents?state=code")[2]["documents"])["access"] == "projects"   # Manage lists every one
        hits(uid) = [h["id"] for h in call(uid, "GET", "/api/search?q=tide")[2]["hits"]]
        @test hits(ada) == [id] && isempty(hits(bea))
        @test only(call(ada, "GET", "/api/search?q=tide")[2]["hits"])["link"] == K.document_link(kb.config, id)   # its page's whole address
        searched = K.site_link(kb.config, "kb/index")                # the site's search page, asked the same
        @test call(ada, "GET", "/api/search?q=tide%20pools")[2]["link"] == (isempty(searched) ? "" : searched * "?q=tide%20pools")
        @test call(ada, "GET", "/api/paper/$id")[1] == 200 && call(bea, "GET", "/api/paper/$id")[1] == 404
        @test call(ada, "GET", "/api/paper-text?id=$id&section=1")[1] == 200 && call(bea, "GET", "/api/paper-text?id=$id&section=1")[1] == 404
        @test call(bea, "GET", "/api/similar/$id")[1] == 404 && call(bea, "GET", "/api/figures?id=$id")[1] == 404
        @test call(bea, "POST", "/api/chat", Dict("paper" => id, "message" => "What is it?"))[1] == 404
        @test call(ada, "GET", "/api/tasks/file-work?codebase=$id&path=src/Tide.jl")[1] == 200
        @test call(bea, "GET", "/api/tasks/file-work?codebase=$id&path=src/Tide.jl")[1] == 404
        @test any(r -> r["kind"] == "code", call(ada, "GET", "/api/tasks/references?project=TD&q=code:src")[2])
        # A codebase of a second project is seen by that project's members too.
        shore = K.add_codebase!(kb, mktempdir(); name = "Shore")
        K.create_project!(kb, "Two"; key = "TW", codebase = shore, owner = ada, by = K.person("Ada"))
        @test call(ada, "POST", "/api/projects/TW/codebases", Dict("codebase" => id))[1] == 200
        @test [(c["id"], c["main"]) for c in call(ada, "GET", "/api/projects/TW")[2]["codebases"]] == [(shore, true), (id, false)]
        @test !K.document_visible(kb, as(bea), id)
        K.set_member!(kb, "TW", "bea@x.org", "viewer"; by = "ada@x.org")
        @test K.document_visible(kb, as(bea), id) && "TW" in K.document_projects(kb, id)
        @test call(ada, "POST", "/api/projects/TW/codebases", Dict("codebase" => id, "remove" => true)) == (200, Dict("codebases" => [id]))
        @test !K.document_visible(kb, as(bea), id)
        # Linking a project to it, or keeping it in a library, shows it to more people: it takes seeing it.
        @test call(bea, "POST", "/api/projects/OT/codebases", Dict("codebase" => id))[1] == 404
        @test call(bea, "POST", "/api/projects", Dict("name" => "Sneak", "key" => "SN", "codebase" => id))[1] == 404
        @test call(bea, "POST", "/api/projects/OT/library", Dict("source" => id))[1] == 404
        K.set_member!(kb, "OT", "ada@x.org", "contributor"; by = "bea@x.org")
        @test call(ada, "POST", "/api/projects/OT/library", Dict("source" => id))[1] == 200
        @test any(x -> x["target"] == id, call(ada, "GET", "/api/projects/OT/library")[2])
        @test !any(x -> x["target"] == id, call(bea, "GET", "/api/projects/OT/library")[2])   # in her project's library, not hers to see

        # The tools answer an agent as they answer the person it works for.
        K._KB[] = kb
        tools = Dict(t.name => t.f for t in K.TOOLS[])
        K.MCP_CALLERS["s-ada"] = (as(ada), K.Dates.now()); K.MCP_CALLERS["s-bea"] = (as(bea), K.Dates.now())
        by(sid, f) = task_local_storage(f, :gate_caller, sid)
        @test occursin("[$id]", by("s-ada", () -> tools["search"]("tide"))) && !occursin(id, by("s-bea", () -> tools["search"]("tide")))
        @test occursin("tide(t)", by("s-ada", () -> tools["read"](id)))
        @test_throws "No codebase $id" by("s-bea", () -> tools["read"](id))
        @test_throws "No codebase $id" by("s-bea", () -> tools["paper"](id))
        @test_throws "No codebase $id" by("s-bea", () -> tools["references"](id))
        @test occursin(id, by("s-ada", () -> tools["papers"]())) && !occursin(id, by("s-bea", () -> tools["papers"]()))
        @test occursin(id, by("s-ada", () -> tools["library"]("OT"))) && !occursin(id, by("s-bea", () -> tools["library"]("OT")))

        # The site every reader is served is built without it; the service answers its pages and data
        # at a built codebase's addresses, to those who may see it, and the 404 page to anyone else.
        K.build_site!(kb.config; build = (out, log) -> begin
            root = mkpath(joinpath(out, "1"))
            write(mkpath(joinpath(root, "kb", "templates")) * "/codebase.html", "<p>codebase template</p>")
            write(joinpath(root, "kb", "templates", "code-file.html"), "<p>file template</p>")
            write(mkpath(joinpath(root, "assets")) * "/kb_templates_codebase.md.H1.js",
                  "page {\"relativePath\":\"kb/templates/codebase.md\"}")
            write(joinpath(root, "index.html"), "home"); write(joinpath(root, "404.html"), "not here")
            write(log, "built")
        end)
        site(uid, path) = K.respond_shared(kb, HTTP.Request("GET", path, ["Cookie" => "kb_session=$(K.start_session!(kb, uid, sh))"]))
        text(r) = String(r.body)
        for path in ("/kb/code/$id/", "/kb/code/$id/files/src_Tide_jl", "/kb-data/codebase/$id/index.json",
                     "/code/$id.json", "/kb-data/code/$id/src_Tide_jl.json", "/code/$id/notebooks/src_notes_jl.json",
                     "/assets/kb_code_$(id)_index.md.H1.c1.js")
            r = site(bea, path)
            @test r.status == 404 && text(r) == "not here"
        end
        @test text(site(ada, "/kb/code/$id/")) == "<p>codebase template</p>"
        @test text(site(ada, "/kb/code/$id/files/src_Tide_jl")) == "<p>file template</p>"
        @test text(site(ada, "/assets/kb_code_$(id)_index.md.H1.c1.js")) == "page {\"relativePath\":\"kb/code/$id/index.md\"}"
        page = site(ada, "/kb-data/codebase/$id/index.json")
        @test HTTP.header(page, "Cache-Control") == "no-store" && JSON.parse(text(page))["title"] == "Tide" &&
              JSON.parse(text(page))["access"] == "projects"
        @test JSON.parse(text(site(ada, "/code/$id.json")))["id"] == id
        @test JSON.parse(text(site(ada, "/kb-data/code/$id/src_Tide_jl.json")))["path"] == "src/Tide.jl"
        @test [x["id"] for x in JSON.parse(text(site(ada, "/code/$id/notebooks/src_notes_jl.json")))["cells"]] == ["intro", "run"]
        @test site(ada, "/kb-data/code/$id/src_None_jl.json").status == 404 && site(ada, "/code/$id/notebooks/src_Tide_jl.json").status == 404
        @test K.codebase_site_response(kb, K.local_caller(kb), "/kb-data/codebase/$id/index.json").status == 200   # run for one person

        # Nor does the dataset carry it: other members' services would show it to all their readers.
        K.set_shared!(kb, [id], true)
        @test !K.publishable(kb, id)
        K.set_document_access!(kb, id, "open")
        @test K.publishable(kb, id)
        # Open again, it is the site's own to serve.
        @test K.codebase_site_response(kb, as(bea), "/kb-data/codebase/$id/index.json") === nothing && hits(bea) == [id]
    finally
        K._KB[] = saved
        delete!(K.MCP_CALLERS, "s-ada"); delete!(K.MCP_CALLERS, "s-bea")
        close(kb)
    end
end

@zset "access to any document" begin
    sh = shared_config(sign_up = :open, default_role = "Reader")
    kb = open_kb(temp_config(shared = sh, layers = Layer[]))
    K.ensure_roles!(kb)
    account(email, roles) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, roles); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    boss, ada, bea = account("boss@example.org", ["Admin"]), account("ada@x.org", ["Learner"]), account("bea@x.org", ["Learner"])
    K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
    K.create_project!(kb, "Other"; key = "OT", owner = bea, by = K.person("Bea"))
    # A kind of document with access that is not a codebase, belonging to projects by the links alone.
    note = K.DocumentKind(; name = "note", prefix = "note-", access = true, summarizer = :summarizer, prompts = K.PAPER.prompts,
                          read = K.PAPER.read, page = slug -> "notes/$slug")
    K.document_kind!(note)
    try
        K.execute!(kb, "INSERT INTO papers (doc_id, title, added_at, kind, access) VALUES ('note-survey', 'Survey notes', ?, 'note', 'projects')",
                   (K.now_iso(),))
        @test K.document_kind("note-survey") === note && isempty(K.document_projects(kb, "note-survey"))
        @test !K.document_visible(kb, as(ada), "note-survey") && K.document_visible(kb, K.local_caller(kb), "note-survey")
        K.link_document!(kb, "note-survey", "RF")
        @test K.document_projects(kb, "note-survey") == ["RF"] && K.documents_projects(kb)["note-survey"] == ["RF"]
        @test K.document_visible(kb, as(ada), "note-survey") && !K.document_visible(kb, as(bea), "note-survey")
        @test K.document_visible(kb, as(boss), "note-survey")                                    # projects.all
        @test K.hidden_documents(kb, as(bea)) == Set(["note-survey"]) && isempty(K.hidden_documents(kb, as(ada)))
        @test_throws "No note note-survey" K.seen_document(kb, as(bea), "note-survey")
        # Opened to every reader, it is every reader's.
        K.set_document_access!(kb, "note-survey", "open")
        @test K.document_visible(kb, as(bea), "note-survey") && isempty(K.hidden_documents(kb, as(bea)))
        K.execute!(kb, "INSERT INTO papers (doc_id, title, added_at) VALUES ('2609.00001', 'Reef patches', ?)", (K.now_iso(),))
        # A paper too can be open to its projects' members alone.
        K.set_document_access!(kb, "2609.00001", "projects")
        @test !K.document_visible(kb, as(bea), "2609.00001")
        K.set_document_access!(kb, "2609.00001", "open")
        @test K.document_visible(kb, as(bea), "2609.00001")
        # A link undone, or its project deleted, no longer shows it.
        K.set_document_access!(kb, "note-survey", "projects")
        K.link_document!(kb, "note-survey", "OT")
        @test K.document_visible(kb, as(bea), "note-survey") && K.document_projects(kb, "note-survey") == ["OT", "RF"]
        K.unlink_document!(kb, "note-survey", "OT")
        @test !K.document_visible(kb, as(bea), "note-survey")
        @test_throws "No project XX" K.link_document!(kb, "note-survey", "XX")
        @test_throws "No document note-none" K.link_document!(kb, "note-none", "RF")
    finally
        filter!(k -> k.name != "note", K.DOCUMENT_KINDS)
        close(kb)
    end
end

@zset "private documents" begin
    sh = shared_config(sign_up = :open, default_role = "Reader")
    kb = open_kb(temp_config(shared = sh, layers = Layer[]))
    K.ensure_roles!(kb)
    account(email, roles) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, roles); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    boss, ada, bea = account("boss@example.org", ["Admin"]), account("ada@x.org", ["Learner"]), account("bea@x.org", ["Learner"])
    access(id) = K.scalar(kb, "SELECT access FROM papers WHERE doc_id = ?", (id,))
    try
        # Brought in for Ada, a new paper is hers alone, whatever anyone else's role.
        id = only(K.add_papers!(kb, ["2609.00002"]; holder = ada))
        @test access(id) == "private" && K.document_holders(kb, id) == [ada]
        @test K.document_visible(kb, as(ada), id) && !K.document_visible(kb, as(bea), id) && !K.document_visible(kb, as(boss), id)
        @test K.document_visible(kb, K.local_caller(kb), id)                                       # run for one person
        @test K.hidden_documents(kb, as(boss)) == Set([id]) && isempty(K.hidden_documents(kb, as(ada)))
        @test_throws "No paper $id" K.seen_document(kb, as(boss), id)
        @test !(id in [d.id for d in K.list_documents(kb; except = K.others_private(kb, as(boss))).documents])
        @test id in [d.id for d in K.list_documents(kb; except = K.others_private(kb, as(ada))).documents]
        # Left out of what is drawn up for every reader, of the site and of the dataset.
        @test id in K.closed_documents(kb) && isempty(K.query(kb, "SELECT 1 FROM papers WHERE doc_id = ? AND $(K.literature_sql())", (id,)))
        @test !K.publishable(kb, id) && K.document_page_source(kb, id) === nothing
        # Its page is answered to its holders alone; an open paper's is the site's.
        @test K.closed_paper_response(kb, as(boss), "/kb-data/papers/2609-00002.json").status == 404
        r = K.closed_paper_response(kb, as(ada), "/kb-data/papers/2609-00002.json")
        @test r.status == 200 && K.JSON.parse(String(r.body))["id"] == id
        # Brought in by Bea for herself too, it is one document held for both.
        K.add_papers!(kb, [id]; holder = bea)
        @test K.document_holders(kb, id) == sort([ada, bea]) && K.document_visible(kb, as(bea), id) && !K.document_visible(kb, as(boss), id)
        # An open paper brought in for a person stays open.
        K.add_papers!(kb, ["2609.00003"])
        K.add_papers!(kb, ["2609.00003"]; holder = ada)
        @test access("2609.00003") == "open" && isempty(K.document_holders(kb, "2609.00003"))
        @test K.closed_paper_response(kb, as(boss), "/kb-data/papers/2609-00003.json") === nothing
        # Brought in for the group, a private paper is every reader's.
        K.add_papers!(kb, [id])
        @test access(id) == "open" && K.document_visible(kb, as(boss), id) && isempty(K.hidden_documents(kb, as(boss)))
        # An upload of Ada's named by its id stays hers.
        K.execute!(kb, "INSERT INTO papers (doc_id, title, added_at, access) VALUES ('doc-0123456789', 'Notes on reefs', ?, 'private')", (K.now_iso(),))
        K.hold_document!(kb, "doc-0123456789", ada)
        K.add_papers!(kb, ["doc-0123456789"])
        @test access("doc-0123456789") == "private" && K.document_holders(kb, "doc-0123456789") == [ada]
        # Made private again with a holder; never without one.
        K.set_document_access!(kb, id, "private"; holder = ada)
        @test access(id) == "private" && !K.document_visible(kb, as(boss), id)
        @test_throws "held for someone" K.set_document_access!(kb, "2609.00003", "private")
        # A person's record is private to them, and a record does not name itself private.
        rid, _ = K.put_record!(kb, "notes", (; key = "k1", title = "Reef notes", date = "2026-11-01", sections = ["Seen" => "Bleaching."]);
                               read = false, label = "Written by hand", holder = bea)
        @test access(rid) == "private" && K.document_holders(kb, rid) == [bea]
        @test K.document_visible(kb, as(bea), rid) && !K.document_visible(kb, as(ada), rid) && !K.document_visible(kb, as(boss), rid)
        @test_throws "\"open\" or \"projects\"" K.as_record((; key = "k2", title = "x", date = "2026-11-01", sections = ["A" => "b"],
                                                                 access = "private"))
    finally
        close(kb)
    end
end

@zset "each person's library space" begin
    HTTP, JSON = K.HTTP, K.JSON
    sh = shared_config(sign_up = :open, default_role = "Reader")
    kb = open_kb(temp_config(shared = sh, layers = Layer[], library_max_gb = 1e-6))       # 1000 bytes each
    K.ensure_roles!(kb)
    account(email, roles) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, roles); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    ada, bea = account("ada@x.org", ["Reader"]), account("bea@x.org", ["Reader"])
    call(c, method, target, body = UInt8[]) = (r = K.handle(kb, HTTP.Request(method, target, [], body), c); (r.status, r.body))
    json(c, method, target, body = UInt8[]) = ((s, b) = call(c, method, target, body); (s, JSON.parse(String(b))))
    note = "/api/library/files/" * HTTP.escapeuri("📄 notes/Reef survey.md")
    K.READ_LIBRARIES[] = false
    try
        # Everyone keeps one, in a space of their own the store keeps under their id.
        @test json(as(ada), "GET", "/api/library/files")[2] == Dict("files" => [], "used" => 0, "limit" => 1000)
        s, f = json(as(ada), "PUT", note, Vector{UInt8}("# Reef survey\nBleaching seen."))
        @test s == 200 && f["path"] == "📄 notes/Reef survey.md" && f["size"] == 29 && length(f["sha256"]) == 64
        @test isfile(joinpath(kb.config.data_dir, "library", "people", string(ada), "📄 notes", "Reef survey.md"))
        @test String(call(as(ada), "GET", note)[2]) == "# Reef survey\nBleaching seen."
        @test only(json(as(ada), "GET", "/api/library/files")[2]["files"])["path"] == "📄 notes/Reef survey.md"
        # Dated by when it last changed where it came from, when that is given.
        @test json(as(ada), "PUT", "/api/library/files/old.md?modified=1577880000", Vector{UInt8}("x"))[2]["modified"] == "2020-01-01T12:00:00Z"
        @test json(as(ada), "DELETE", "/api/library/files/old.md")[2]["removed"]
        # Nobody reaches another's: Bea's space is her own, and empty.
        @test call(as(bea), "GET", note)[1] == 404 && isempty(json(as(bea), "GET", "/api/library/files")[2]["files"])
        @test call(K.ANONYMOUS, "GET", "/api/library/files")[1] == 401
        # A change made over a version someone else has changed since is refused, a removal too.
        @test call(as(ada), "PUT", note * "?base=" * "0"^64, Vector{UInt8}("other"))[1] == 409
        @test call(as(ada), "PUT", note * "?base=", Vector{UInt8}("other"))[1] == 409             # (none was to be there)
        s, g = json(as(ada), "PUT", note * "?base=" * f["sha256"], Vector{UInt8}("# Reef survey\nNone seen."))
        @test s == 200 && g["sha256"] != f["sha256"]
        @test call(as(ada), "DELETE", note * "?base=" * f["sha256"])[1] == 409
        # A space holds no more than its limit.
        @test call(as(ada), "PUT", "/api/library/files/big.pdf", zeros(UInt8, 990))[1] == 413
        @test json(as(ada), "DELETE", note * "?base=" * g["sha256"])[2]["removed"]
        @test json(as(ada), "GET", "/api/library/files")[2]["used"] == 0
        @test call(as(ada), "PUT", "/api/library/files/big.pdf", zeros(UInt8, 990))[1] == 200
        # A file's place is relative and plain.
        for bad in ("../x", "a/./b", "a\\b", "x\ty")
            @test_throws "Not a file's place" K.library_path(bad)
        end
        @test K.library_path("e\u0301.md") == "\u00e9.md"                                            # composed, as a Mac writes it otherwise
        # A token for the library alone reaches it and nothing else.
        t = K.create_token!(kb, bea; name = "vault", permissions = ["library"]).token
        tc = K.token_caller(kb, t)
        @test call(tc, "GET", "/api/library/files")[1] == 200 && call(tc, "GET", "/api/search?q=reef")[1] == 403
        # Run for one person, the space is theirs.
        @test K.library_space(K.local_caller(kb)) == "people/local"
    finally
        K.READ_LIBRARIES[] = true
        close(kb)
    end
    # The libraries are kept apart from the dataset, which others read.
    d = mktempdir()
    @test_throws "overlaps the dataset's" K.validate(temp_config(dataset = K.DatasetConfig(; store = "dir:$d"),
                                                                library = K.StoreConfig(; store = "dir:$d/library")))
    @test_throws "overlaps the dataset's" K.validate(temp_config(dataset = K.DatasetConfig(; store = "s3", endpoint = "https://e", bucket = "b", prefix = "kb"),
                                                                library = K.StoreConfig(; store = "s3", endpoint = "https://e/", bucket = "b", prefix = "kb/people")))
    @test K.validate(temp_config(dataset = K.DatasetConfig(; store = "s3", endpoint = "https://e", bucket = "b", prefix = "kb"),
                                 library = K.StoreConfig(; store = "s3", endpoint = "https://e", bucket = "b", prefix = "libraries"))) isa K.Config
end

@zset "record access" begin
    HTTP, JSON = K.HTTP, K.JSON
    sh = shared_config(sign_up = :open, default_role = "Reader")
    kb = open_kb(temp_config(shared = sh, layers = Layer[]))
    K.ensure_roles!(kb)
    account(email, roles) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, roles); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    call(uid, method, target, body = nothing) = (r = K.handle(kb, HTTP.Request(method, target, ["Content-Type" => "application/json"],
                                                                                body === nothing ? UInt8[] : JSON.json(body)), as(uid));
                                                  (r.status, JSON.parse(String(r.body))))
    boss, ada, bea, rowan = account("boss@example.org", ["Admin"]), account("ada@x.org", ["Learner"]), account("bea@x.org", ["Learner"]),
                            account("rowan@x.org", ["Curator"])
    K.create_project!(kb, "Pumps"; key = "PU", owner = ada, by = K.person("Ada"))
    K.create_project!(kb, "Other"; key = "OT", owner = bea, by = K.person("Bea"))
    png = tempname() * ".png"
    K.PNGFiles.save(png, fill(K.RGB{K.N0f8}(0.2, 0.4, 0.6), 20, 30))
    id, _ = put_record!(kb, "notes", (; key = "pump-test", title = "Pump test review", date = "2026-10-02",
                                       people = ["Ada", "Rowan", "Bea"], label = "Meeting notes written up by a tool",
                                       sections = ["Results" => "Rowan reported the impeller held its pressure.\n\n![](screen-1)"],
                                       figures = [(; name = "screen-1", caption = "Pressure over time", image = png)]); read = false)
    K.read_record!(kb, id)
    saved = K._KB[]
    try
        # Linked to no project, it is seen only by those who manage documents, and whoever runs it alone.
        @test K.paper_row(kb, id).access == "projects" && isempty(K.document_projects(kb, id))
        @test K.document_visible(kb, as(rowan), id) && K.document_visible(kb, as(boss), id) && K.document_visible(kb, K.local_caller(kb), id)
        @test !K.document_visible(kb, as(ada), id) && !K.document_visible(kb, as(bea), id)
        # Those who manage documents link it to a project, whose members then see it.
        @test call(bea, "POST", "/api/documents/$id/projects", Dict("project" => "PU"))[1] == 403
        @test call(rowan, "POST", "/api/documents/$id/projects", Dict("project" => "XX"))[1] == 404
        @test call(rowan, "POST", "/api/documents/2609.00001/projects", Dict("project" => "PU"))[1] == 404     # (no such paper here)
        @test call(rowan, "POST", "/api/documents/$id/projects", Dict("project" => "OT")) == (200, Dict("id" => id, "projects" => ["OT"]))
        @test call(rowan, "POST", "/api/documents/$id/projects", Dict("project" => "OT", "remove" => true))[2]["projects"] == []
        call(rowan, "POST", "/api/documents/$id/projects", Dict("project" => "PU"))
        @test K.document_visible(kb, as(ada), id) && !K.document_visible(kb, as(bea), id)
        @test only(call(rowan, "GET", "/api/documents?state=record")[2]["documents"])["projects"] == ["PU"]   # Manage lists every one

        # To its project's members it is listed, found, read and shown with what it is; to anyone else it is none.
        listed(uid, target = "/api/records") = [x["id"] for x in call(uid, "GET", target)[2]]
        @test listed(ada) == [id] && isempty(listed(bea)) && listed(ada, "/api/records?project=PU") == [id] &&
              isempty(listed(ada, "/api/records?project=OT")) && isempty(listed(ada, "/api/records?source=minutes"))
        @test only(call(ada, "GET", "/api/records")[2])["label"] == "Meeting notes written up by a tool"
        @test only(call(ada, "GET", "/api/projects/PU")[2]["records"])["id"] == id
        hits(uid, q = "impeller") = call(uid, "GET", "/api/search?q=$q")[2]["hits"]
        @test only(hits(ada))["id"] == id && isempty(hits(bea))
        @test only(hits(ada))["record"] == Dict("label" => "Meeting notes written up by a tool", "day" => "2 October 2026", "source" => "notes")
        @test occursin("record of the group's own work", only(hits(ada))["note"])
        @test isempty(hits(ada, "impeller&kinds=paper,code")) && length(hits(ada, "impeller&kinds=record")) == 1
        @test call(ada, "GET", "/api/paper/$id")[1] == 200 && call(bea, "GET", "/api/paper/$id")[1] == 404
        @test call(bea, "GET", "/api/figures?id=$id")[1] == 404 && only(call(ada, "GET", "/api/figures?id=$id")[2])["label"] == "screen-1"
        figure(uid) = K.handle(kb, HTTP.Request("GET", "/api/figures/$id/fig-1.webp"), as(uid)).status
        @test figure(ada) == 200 && figure(bea) == 404
        @test call(bea, "POST", "/api/chat", Dict("paper" => id, "message" => "What was decided?"))[1] == 404

        # The tools answer an agent as they answer the person it works for, and say what a record is.
        K._KB[] = kb
        tools = Dict(t.name => t.f for t in K.TOOLS[])
        K.MCP_CALLERS["s-ada"] = (as(ada), K.Dates.now()); K.MCP_CALLERS["s-bea"] = (as(bea), K.Dates.now())
        by(sid, f) = task_local_storage(f, :gate_caller, sid)
        found = by("s-ada", () -> tools["search"]("impeller"))
        @test occursin("[$id]", found) && occursin("record of the group's own work, from 2 October 2026", found)
        @test !occursin(id, by("s-bea", () -> tools["search"]("impeller")))
        @test occursin("not as established", by("s-ada", () -> tools["read"](id))) && occursin("impeller", by("s-ada", () -> tools["read"](id)))
        @test occursin("From notes; linked to PU", by("s-ada", () -> tools["paper"](id)))
        @test_throws "No record $id" by("s-bea", () -> tools["read"](id))
        @test occursin("[$id] Pump test review: 2 October 2026, with Ada, Rowan and Bea", by("s-ada", () -> tools["records"]()))
        @test by("s-bea", () -> tools["records"]()) == "No records."
        @test !occursin(id, by("s-ada", () -> tools["papers"]()))                               # not one of the papers
        @test occursin("Pressure over time", by("s-ada", () -> tools["figures"](id)))
        @test occursin("screen-1 of $id: Pressure over time", by("s-ada", () -> tools["figure"](id, "screen-1")))
        @test occursin("record of the group's own work", K.chat_context(kb, id))                          # the tutor is told too

        # Presence: present shows only that someone is on a board; planning also the task they have open,
        # what they write on it and whom they follow; hidden nothing. Only to those who reach the project.
        empty!(K.PRESENCE_BOARDS)
        K.report_presence!(as(ada), "present"; project = "PU", open = "PU-1", draft_ref = "PU-1", draft = "Not yet")
        p = only(K.presence(kb, as(boss)))
        @test p.name == as(ada).name && p.project == "PU" && !p.planning && p.open == "" && p.draft == ""
        @test isempty(K.presence(kb, as(ada))) && isempty(K.presence(kb, as(bea)))          # not yourself; not outside the project
        v = K.PRESENCE_VERSION[]
        K.report_presence!(as(ada), "present"; project = "PU")
        @test K.PRESENCE_VERSION[] == v                                                     # nothing new to show: no one is told
        K.report_presence!(as(ada), "planning"; project = "pu", open = "pu-1", draft_ref = "PU-1", draft = "The seals leak")
        p = only(K.presence(kb, as(boss)))
        @test p.planning && p.open == "PU-1" && p.draft == "The seals leak" && K.PRESENCE_VERSION[] > v
        K.report_presence!(as(boss), "planning"; project = "PU", following = as(ada).user_id)
        @test only(K.presence(kb, as(ada))).following == as(ada).user_id
        K.report_presence!(as(ada), "hidden"; project = "PU")
        @test isempty(K.presence(kb, as(boss)))
        K.report_presence!(as(ada), "present"; project = "PU")
        K.report_presence!(as(boss), "present"; project = "PU", at = time() + K.PRESENT_SECONDS + 1)   # Ada stopped reporting: gone
        @test isempty(K.presence(kb, as(rowan); at = time() + K.PRESENT_SECONDS + 1) |> ps -> filter(q -> q.name == as(ada).name, ps))
        @test_throws "hidden, present or planning" K.report_presence!(as(ada), "watching"; project = "PU")
        # The pen: whoever plans on a board, and those following them, point and draw for each other;
        # someone merely there sees none of it.
        empty!(K.PRESENCE_BOARDS); empty!(K.INK)
        K.report_presence!(as(ada), "planning"; project = "PU")
        K.report_presence!(as(boss), "present"; project = "PU", following = as(ada).user_id)
        K.report_presence!(as(rowan), "present"; project = "PU")
        @test K.in_session(as(ada), "PU") && K.in_session(as(boss), "pu") && !K.in_session(as(rowan), "PU")
        K.add_ink!(as(boss), "PU", "s1", "[{\"a\":\"ref:PU-1\",\"p\":\"\",\"x\":0.5,\"y\":0.5,\"d\":1}]")
        seen = K.ink_since(as(ada), "PU", 0; timeout = 0)
        @test only(seen.strokes).name == as(boss).name && only(seen.strokes).stroke == "s1" && seen.seq == K.INK_SEQ[]
        @test isempty(K.ink_since(as(boss), "PU", 0; timeout = 0).strokes)                     # not one's own
        @test isempty(K.ink_since(as(rowan), "PU", 0; timeout = 0).strokes)                    # not outside the session
        @test_throws "in a session" K.add_ink!(as(rowan), "PU", "s2", "[]")
        empty!(K.PRESENCE_BOARDS); empty!(K.INK)
        made = K.create_task!(kb, "PU", "Check the seals"; by = K.person("Ada Lovelace"; id = "ada@x.org"))
        did = K.people_did(kb, "PU", as(boss))
        @test first(did).who == "Ada Lovelace" && first(did).kind == "created" && first(did).ref == made && first(did).title == "Check the seals"
        @test first(did).event == first(K.task(kb, made).activity).id                       # opened at it
        author = K.person("Ada Lovelace"; id = "ada@x.org")
        note = K.note_task!(kb, made, "First reading"; by = author)
        later = K.note_task!(kb, made, "Second reading"; by = author)
        K.execute!(kb, "UPDATE task_events SET at = ? WHERE id = ?", (K.iso_ago(K.Minute(2)), note))
        K.execute!(kb, "UPDATE task_events SET at = ? WHERE id = ?", (K.iso_ago(K.Minute(1)), later))
        K.edit_note!(kb, made, note, "Corrected reading"; by = author)
        did = K.people_did(kb, "PU", as(boss))
        notes = filter(e -> e.event in (later, note), did)
        @test [e.event for e in notes] == [later, note]
        @test isempty(notes[1].edited_at) && notes[2].edited_at == only(K.note_history(kb, note)).at
        ada_named = K.Caller(as(ada).user_id, "Ada Lovelace", "ada@x.org", Set(["tasks.view"]), :session, nothing, nothing, nothing)
        @test !any(e -> e.who == "Ada Lovelace", K.people_did(kb, "PU", ada_named))             # your own are left out

        # The bibliography holds the records the caller sees, cited by their ids, and only what `keys` names.
        bib(caller, q = "", headers = Pair{String,String}[]) = K.handle(kb, HTTP.Request("GET", "/api/bib$q", headers), caller)
        r = bib(as(ada))
        @test r.status == 200 && HTTP.header(r, "Content-Type") == "text/plain; charset=utf-8"
        entry = String(r.body)
        @test occursin("@misc{$(K.cite_key(kb, id)),", entry) && occursin("date = {2026-10-02}", entry) &&
              occursin("howpublished = {Meeting notes written up by a tool}", entry) && occursin("title = {{Pump test review}}", entry)
        @test !occursin(id, String(bib(as(bea)).body))
        @test occursin(id, String(bib(as(ada), "?keys=arXiv:2401.00001,$id").body)) &&
              startswith(String(bib(as(ada), "?keys=arXiv:2401.00001").body), "% The documents of the knowledge base: 0 entries.")
        @test bib(as(ada), "", ["If-None-Match" => HTTP.header(r, "ETag")]).status == 304          # unchanged: asked again cheaply
        tutor_only = K.create_token!(kb, ada; name = "tutor only", permissions = ["tutor"]).token
        @test bib(K.ANONYMOUS).status == 401 && bib(K.token_caller(kb, tutor_only)).status == 403
        # Membership decides which records a token sees, whatever it may do with the project's tasks.
        read_only = K.token_caller(kb, K.create_token!(kb, ada; name = "read only", permissions = ["read"]).token)
        @test occursin("@misc{$(K.cite_key(kb, id)),", String(bib(read_only).body)) && K.project_access(kb, read_only, "PU") == K.NO_ACCESS

        # No page of it is built; the service answers its page, script and data, to those who may see it.
        site_dir, public = mktempdir(), mktempdir()
        nav = write_site(kb, site_dir, public; related = false)
        @test nav.records == "records.md" && occursin("<KBRecords />", read(joinpath(site_dir, "records.md"), String))
        @test read(joinpath(site_dir, "templates", "record.md"), String) == K.template_markdown("records")
        @test !ispath(joinpath(public, "kb-data", "records")) && !ispath(joinpath(site_dir, "records"))
        @test K.site_from_json(K.site_json(nav)).records == "records.md"
        K.build_site!(kb.config; build = (out, log) -> begin
            root = mkpath(joinpath(out, "1"))
            write(mkpath(joinpath(root, "kb", "templates")) * "/record.html", "<p>record template</p>")
            write(mkpath(joinpath(root, "assets")) * "/kb_templates_record.md.H1.js",
                  "page {\"relativePath\":\"kb/templates/record.md\"}")
            write(joinpath(root, "index.html"), "home"); write(joinpath(root, "404.html"), "not here")
            write(log, "built")
        end)
        site(uid, path) = K.respond_shared(kb, HTTP.Request("GET", path, ["Cookie" => "kb_session=$(K.start_session!(kb, uid, sh))"]))
        text(r) = String(r.body)
        for path in ("/kb/records/$id", "/kb-data/records/$id.json", "/assets/kb_records_$(id).md.H1.c1.js")
            r = site(bea, path)
            @test r.status == 404 && text(r) == "not here"
        end
        @test site(ada, "/kb-data/records/rec-notes-none.json").status == 404
        # The pages need `read`: a token made without it is refused them.
        bearer(token) = K.respond_shared(kb, HTTP.Request("GET", "/", ["Authorization" => "Bearer $token"]))
        @test bearer(tutor_only).status == 403 && text(bearer(K.create_token!(kb, ada; name = "pages", permissions = ["read"]).token)) == "home"
        @test text(site(ada, "/kb/records/$id")) == "<p>record template</p>"
        @test text(site(ada, "/assets/kb_records_$(id).md.H1.c1.js")) == "page {\"relativePath\":\"kb/records/$id.md\"}"
        page = site(ada, "/kb-data/records/$id.json")
        data = JSON.parse(text(page))
        @test HTTP.header(page, "Cache-Control") == "no-store" && data["title"] == "Pump test review" && data["day"] == "2 October 2026" &&
              data["label"] == "Meeting notes written up by a tool" && data["projects"] == [Dict("key" => "PU", "name" => "Pumps")]
        @test occursin("![Pressure over time](/api/figures/$id/fig-1.webp)", only(data["sections"])["text"]) && only(data["figures"])["placed"]
        # Cited as a record: dated to the day, described by how it was made.
        @test data["cite"]["reference"] == "@$id" && occursin("(2026, October 2). Pump test review [Meeting notes written up by a tool].", data["cite"]["citation"])
        # Run for one person, every record is theirs; open, it is still served, never built.
        @test K.record_site_response(kb, K.local_caller(kb), "/kb-data/records/$id.json").status == 200
        K.set_document_access!(kb, id, "open")
        @test site(bea, "/kb-data/records/$id.json").status == 200
        write_site(kb, site_dir, public; related = false)
        @test !ispath(joinpath(public, "kb-data", "records"))
        # Nor does the dataset carry it, open and marked shared.
        K.set_shared!(kb, [id], true)
        @test !K.publishable(kb, id)
        # A change to a record writes only the page listing them.
        @test K.write_site_changes!(kb, site_dir, public, [id]) == 0
    finally
        K._KB[] = saved
        delete!(K.MCP_CALLERS, "s-ada"); delete!(K.MCP_CALLERS, "s-bea")
        close(kb)
    end
end

@zset "record sources on the API" begin
    HTTP, JSON = K.HTTP, K.JSON
    kb = open_kb(temp_config(layers = Layer[]))
    K.ensure_roles!(kb)
    saved = K.SOURCES[]
    K.READ_PUT[] = false
    sh = shared_config(sign_up = :open, default_role = "Reader")
    caller(email, roles) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true);
                            K.set_roles!(kb, uid, roles); K.session_caller(kb, K.start_session!(kb, uid, sh)))
    reader, curator, admin = caller("r@x.org", ["Reader"]), caller("c@x.org", ["Curator"]), caller("a@x.org", ["Admin"])
    call(c, method, target, body = nothing) = (r = K.handle(kb, HTTP.Request(method, target, ["Content-Type" => "application/json"],
                                                                             body === nothing ? UInt8[] : JSON.json(body)), c);
                                               (r.status, JSON.parse(String(r.body))))
    try
        poll_notes(run) = put!(run, (; key = "k1", title = "Pump review", date = "2026-10-02", sections = ["Notes" => "It held."]))
        record_source!("zz-notes"; label = "Written up by a stand-in", every = 3600, poll = poll_notes, api = K.PLUGIN_API)
        # Records of a source no package registers here any more.
        put_record!(kb, "zz-gone", (; key = "k1", title = "Old review", date = "2026-09-01", sections = ["Notes" => "Long ago."]); read = false)
        put_record!(kb, "zz-gone", (; key = "k2", title = "Older review", date = "2026-08-01", sections = ["Notes" => "Longer ago."]); read = false)

        # Those who manage documents see the sources and run them; only an Admin removes a source's records.
        @test call(reader, "GET", "/api/sources")[1] == 403
        @test K.find_route("POST", ["api", "sources", "x", "run"])[1].need == "paper.manage"
        @test K.find_route("POST", ["api", "sources", "x", "purge"])[1].need == "records.purge"
        @test "records.purge" in K.user_permissions(kb, admin.user_id) && !K.can(curator, "records.purge")
        s, r = call(curator, "GET", "/api/sources")
        byname = Dict(x["name"] => x for x in r["sources"])
        @test s == 200 && r["mode"] == "local"
        @test byname["zz-notes"]["registered"] && byname["zz-notes"]["polls"] && byname["zz-notes"]["here"] &&
              byname["zz-notes"]["every"] == 3600 && byname["zz-notes"]["outcome"] === nothing && byname["zz-notes"]["records"] == 0
        @test !byname["zz-gone"]["registered"] && byname["zz-gone"]["records"] == 2 && byname["zz-gone"]["label"] == ""
        @test byname["upload"]["uploads"] && !byname["upload"]["polls"] && byname["upload"]["next"] === nothing
        s, r = call(curator, "POST", "/api/sources/zz-notes/run", Dict())
        @test s == 200 && wait(K.get_job(r["job"])).status == :done
        x = only(filter(x -> x["name"] == "zz-notes", call(curator, "GET", "/api/sources")[2]["sources"]))
        @test x["outcome"] == "ok" && x["added"] == 1 && x["records"] == 1 && x["next"] !== nothing && !x["running"]
        @test call(curator, "POST", "/api/sources/zz-notes/pause", Dict())[1] == 200
        x = only(filter(x -> x["name"] == "zz-notes", call(curator, "GET", "/api/sources")[2]["sources"]))
        @test x["paused"] && x["next"] === nothing
        @test call(curator, "POST", "/api/sources/zz-notes/resume", Dict())[1] == 200 && !K.source_status(kb, "zz-notes")["paused"]
        @test call(curator, "POST", "/api/sources/zz-gone/run", Dict())[1] == 404
        @test call(curator, "POST", "/api/sources/upload/run", Dict())[1] == 400
        # Uploaded on a project's page, a record needs its uploader to contribute to that project.
        K.create_project!(kb, "Pumps"; key = "PU", owner = admin.user_id, by = K.person("Ada"))
        up(c, q) = K.handle(kb, HTTP.Request("POST", "/api/records/upload?name=n.md&date=2026-10-05&$q", ["Content-Type" => "text/markdown"],
                                             "# Standup\n\nAll well.\n"), c).status
        @test up(reader, "") == 403 && up(curator, "") == 400 && up(curator, "project=PU") == 404
        K.set_member!(kb, "PU", "c@x.org", "contributor")
        @test up(curator, "project=PU") == 200
        @test only(K.mentions(kb, K.record_id("upload", "2026-10-05 n"))).author == K.caller_name(curator)

        # Removing a source's records is confirmed with their count.
        @test call(curator, "POST", "/api/sources/zz-gone/purge", Dict("count" => 2))[1] == 403
        s, r = call(admin, "POST", "/api/sources/zz-gone/purge", Dict())
        @test s == 409 && r["count"] == 2 && occursin("2 record", r["error"])
        @test call(admin, "POST", "/api/sources/zz-gone/purge", Dict("count" => 1))[1] == 409
        s, r = call(admin, "POST", "/api/sources/zz-gone/purge", Dict("count" => 2))
        @test s == 200 && r["removed"] == 2 && isempty(K.query(kb, "SELECT 1 FROM records WHERE source = 'zz-gone'"))
        @test first(K.audit_log(kb)).action == "sources/zz-gone/purge"
    finally
        K.SOURCES[] = saved
        K.READ_PUT[] = true
        close(kb)
    end
end

@zset "the shared service" begin
    HTTP, JSON = K.HTTP, K.JSON
    sh = shared_config(base_url = "https://kb.example.org", sign_up = :open, default_role = "Reader",
                       providers = [K.Provider(name = "Campus Login", kind = :oidc, issuer = "https://idp.example.org", client_id = "c")])
    kb = open_kb(temp_config(shared = sh))
    K.ensure_roles!(kb)
    c = kb.config

    # Builds: each into a folder of its own, switched to in one step; a failed one leaves the site up.
    version = Ref(0)
    function fake_build(out, log)
        version[] += 1
        mkpath(joinpath(out, "1", "assets")); mkpath(joinpath(out, "1", "papers"))
        write(joinpath(out, "1", "index.html"), "home $(version[])")
        write(joinpath(mkpath(joinpath(out, "1", "kb")), "index.html"), "search")
        write(joinpath(out, "1", "findings.html"), "findings")
        write(joinpath(out, "1", "papers", "a.html"), "paper a")
        write(joinpath(out, "1", "assets", "chunk.Hash000$(version[]).js"), "chunk $(version[])")
        write(log, "built")
    end
    failing(out, log) = error("vitepress fell over")
    id1 = K.build_site!(c; build = fake_build)
    @test read(K.site_file(c, "/"), String) == "home 1"
    sleep(1.1)                                                     # build ids are by the second
    K.build_site!(c; build = fake_build)
    @test read(K.site_file(c, "/index.html"), String) == "home 2"
    @test read(K.site_file(c, "/papers/a"), String) == "paper a"                       # clean addresses
    @test read(K.site_file(c, "/assets/chunk.Hash0001.js"), String) == "chunk 1"       # an earlier build's asset
    @test K.site_file(c, "/../../etc/passwd") === nothing && K.site_file(c, "/nowhere") === nothing
    # Each file carries an ETag of its content: a browser with the current copy is told so, without
    # the file. Hashed assets are kept for good, images for a day, the rest asked about each time.
    page = K.site_file(c, "/index.html")
    r = K.file_response(page)
    tag = HTTP.header(r, "ETag")
    @test r.status == 200 && HTTP.header(r, "Cache-Control") == "no-cache" && length(tag) == 34
    again = K.file_response(page; req = HTTP.Request("GET", "/index.html", ["If-None-Match" => "\"other\", $tag"]))
    @test again.status == 304 && isempty(again.body) && HTTP.header(again, "ETag") == tag
    @test K.file_response(page; req = HTTP.Request("GET", "/index.html", ["If-None-Match" => "\"other\""])).status == 200
    same = tempname() * ".html"
    cp(page, same)
    @test HTTP.header(K.file_response(same), "ETag") == tag                                 # the content's, wherever it is
    write(same, "changed")
    @test HTTP.header(K.file_response(same), "ETag") != tag
    @test HTTP.header(K.file_response(K.site_file(c, "/assets/chunk.Hash0001.js")), "Cache-Control") == "public, max-age=31536000, immutable"
    logo = joinpath(mkpath(joinpath(mktempdir(), "content", "assets")), "logo.png")        # a name kept when it changes
    write(logo, "png")
    @test HTTP.header(K.file_response(logo), "Cache-Control") == "no-cache"
    figure = tempname() * ".png"; write(figure, "png")
    @test HTTP.header(K.file_response(figure), "Cache-Control") == "public, max-age=86400"
    # A phone installing the site is given the logo it has now, under a name of its own.
    icon() = K.web_manifest(c)["icons"][1]["src"]
    before = icon()
    own = K.content_path(c, "assets", "logo.png")
    @test !isfile(own) && startswith(before, "zemi-icon-192.png?v=")
    mkpath(dirname(own)); write(own, "another logo")
    @test icon() != before
    rm(own)
    svg = tempname() * ".svg"; write(svg, "<svg></svg>")
    @test HTTP.header(K.file_response(svg), "Content-Security-Policy") == "sandbox"            # no script on the site's origin
    @test_throws ErrorException K.build_site!(c; build = failing)
    @test read(K.site_file(c, "/"), String) == "home 2"
    # One failing part way leaves its log, not its folder.
    half(out, log) = (mkpath(joinpath(out, "1")); write(log, "half"); error("vitepress fell over"))
    sleep(1.1)
    @test_throws ErrorException K.build_site!(c; build = half)
    failed_id = chop(last(sort(filter(endswith(".log"), readdir(K.builds_dir(c))))); tail = 4)
    @test !isdir(joinpath(K.builds_dir(c), failed_id)) && isfile(joinpath(K.builds_dir(c), failed_id * ".log"))
    # The site is built under its folder's real path, the data folder reached through a link or not.
    linked = mktempdir()
    real = mkpath(joinpath(linked, "real", "data"))
    symlink(dirname(real), joinpath(linked, "link"))
    lc = K.Config(; data_dir = joinpath(linked, "link", "data"))
    @test K.builds_dir(lc) == joinpath(realpath(real), "site", "builds")
    @test K.real_path(joinpath(linked, "link", "nothing", "here")) == joinpath(realpath(linked), "real", "nothing", "here")

    # Requests while a build runs make one more build, not one each.
    gate = Channel{Nothing}(1)
    slow(out, log) = (take!(gate); sleep(1.1); fake_build(out, log))
    before = version[]
    K.request_build!(c; build = slow)
    foreach(_ -> K.request_build!(c; build = slow), 1:5)
    put!(gate, nothing); put!(gate, nothing)
    timedwait(() -> !K.SITE.building, 30)
    @test version[] == before + 2 && K.SITE.error === nothing
    # A build that settles first takes in what is asked for meanwhile: one build for a run of changes.
    before = version[]
    K.request_build!(c; build = fake_build, settle = 0.5)
    foreach(_ -> K.request_build!(c; build = fake_build, settle = 0.5), 1:5)
    timedwait(() -> !K.SITE.building, 30)
    @test version[] == before + 1
    # Pruned to the builds that built, the newest two and the one served, and the failed one's log goes.
    @test count(n -> occursin(r"^\d{8}T\d{6}$", n), readdir(K.builds_dir(c))) <= 3
    @test !isfile(joinpath(K.builds_dir(c), failed_id * ".log"))

    # Who may have what.
    req(method, target; headers = Pair{String,String}[], body = "") = K.respond_shared(kb, HTTP.Request(method, target, headers, body))
    r = req("GET", "/papers/a")
    @test r.status == 302 && HTTP.header(r, "Location") == "/auth/sign-in?return_to=" * HTTP.escapeuri("/papers/a")
    page = String(req("GET", "/auth/sign-in?return_to=/papers/a").body)
    @test occursin("/auth/login/campus-login?return_to=%2Fpapers%2Fa", page) && occursin("/auth/paste", page)
    # The site's icon is anyone's, wherever a client looks for it: the logo, before signing in.
    for (path, file, type) in (("/favicon.ico", "favicon.ico", "image/x-icon"), ("/favicon-32x32.png", "icon.png", "image/png"),
                               ("/apple-touch-icon.png", "logo.png", "image/png"), ("/android-chrome-192x192.png", "logo.png", "image/png"))
        icon = req("GET", path)
        @test icon.status == 200 && HTTP.header(icon, "Content-Type") == type && HTTP.header(icon, "Access-Control-Allow-Origin") == "*"
        @test icon.body == read(K.site_icon(kb.config, file))
    end
    @test length(read(K.site_icon(kb.config))) < 16_000                                             # the small one is small
    @test occursin("""<link rel="icon" type="image/png" href="/favicon.png">""", page)
    # A shared site uses its network-only worker even if the files came from a public demo build.
    served = K.current_site(c)
    K.write_install_files(c, served)
    write(joinpath(served, "zemi-sw.js"), "// public demo worker")
    @test req("GET", "/zemi-sw.js").body == read(K.SERVICE_WORKER)
    manifest = JSON.parse(String(req("GET", "/manifest.webmanifest").body))
    @test manifest["start_url"] == manifest["scope"] == "./"
    for icon in manifest["icons"]
        r = req("GET", "/" * icon["src"])
        @test r.status == 200 && HTTP.header(r, "Content-Type") == "image/png"
        @test join(size(K.PNGFiles.load(IOBuffer(r.body))), "x") == icon["sizes"]
    end
    @test req("GET", "/api/status").status == 401
    @test !HTTP.hasheader(req("GET", "/api/status"), "Access-Control-Allow-Origin")       # no other site reads its answers

    uid = K.sign_in!(kb, sh, "Campus Login", "s1"; email = "r@x.org", verified = true)
    secret = K.start_session!(kb, uid, sh)
    signed = ["Cookie" => "other=1; kb_session=$secret"]
    @test String(req("GET", "/papers/a"; headers = signed).body) == "paper a"
    @test String(req("GET", "/kb/?q=reef"; headers = signed).body) == "search"
    old = req("GET", "/generated/kb/papers/a.html?from=note"; headers = signed)                 # a link kept from before
    @test old.status == 301 && HTTP.header(old, "Location") == "/kb/papers/a.html?from=note"
    old = req("GET", "/generated/notebooks/tides.html"; headers = signed)                      # a notebook's page, as it was
    @test old.status == 301 && HTTP.header(old, "Location") == "/notebooks/tides.html"
    @test String(req("GET", "/findings"; headers = signed).body) == "findings"
    @test req("GET", "/api/status"; headers = signed).status == 200
    # A change with the cookie must come from the site's own pages, with the API's header.
    add = JSON.json(Dict("arxiv" => "2609.00002"))
    @test req("POST", "/api/documents"; headers = signed, body = add).status == 403
    @test req("POST", "/api/documents"; headers = [signed; "X-Zemi" => "1"; "Origin" => "https://evil.example"], body = add).status == 403
    r = req("POST", "/api/documents"; headers = [signed; "X-Zemi" => "1"; "Origin" => "https://kb.example.org"], body = add)
    @test r.status == 403 && JSON.parse(String(r.body))["permission"] == "paper.add"        # it got through, to the role
    # A token needs no header: a browser never sends one by itself.
    tok = K.create_token!(kb, uid; name = "script").token
    @test req("GET", "/api/status"; headers = ["Authorization" => "Bearer $tok"]).status == 200
    @test req("GET", "/api/status"; headers = ["Authorization" => "Bearer zemi_nope"]).status == 401

    # Signing out ends the session.
    r = req("POST", "/auth/sign-out"; headers = [signed; "X-Zemi" => "1"])
    @test r.status == 204 && occursin("Max-Age=0", HTTP.header(r, "Set-Cookie")) && occursin("Secure", HTTP.header(r, "Set-Cookie"))
    @test req("GET", "/api/status"; headers = signed).status == 401
    @test K.METRICS["site"].count >= 2 && haskey(K.METRICS, "GET /api/status")
    close(kb)
end

@zset "server source revision" begin
    root = mktempdir()
    stamp = joinpath(root, "REVISION")
    @test K.server_revision(root).commit === nothing
    write(stamp, "\$Format:%H\$\n")
    @test K.server_revision(root).commit === nothing
    for n in (40, 64)
        sha = repeat("a", n)
        write(stamp, sha * "\n")
        @test K.server_revision(root) == (; commit = sha, modified = false)
        write(stamp, sha * "-dirty\n")
        @test K.server_revision(root) == (; commit = sha, modified = true)
    end
    run(`git -C $root init --quiet`)
    run(`git -C $root add REVISION`)
    run(`git -C $root -c user.name=Test -c user.email=test@example.org -c commit.gpgsign=false commit --quiet -m initial`)
    head = readchomp(`git -C $root rev-parse HEAD`)
    @test K.server_revision(root) == (; commit = head, modified = false)
    open(io -> println(io, "changed"), stamp, "a")
    @test K.server_revision(root) == (; commit = head, modified = true)
    # An extracted package inside someone else's checkout must never pick up the parent's HEAD.
    @test K.server_revision(mkdir(joinpath(root, "package"))).commit === nothing
end

@zset "settings and the admin pages' API" begin
    HTTP, JSON = K.HTTP, K.JSON
    dir = mktempdir()
    cfg = joinpath(dir, "config.toml")
    write(cfg, """data_dir = "$(joinpath(dir, "data"))"\ncollection_prefix = "zemi_test"\nsummarizer = "opus-agent-pdf"\n""")
    withenv("ZEMI_CONFIG" => cfg) do
        kb = open_kb(K.load_config())
        K.ensure_roles!(kb)
        c = kb.config
        @test K.settings_path() == joinpath(dir, "config.settings.toml")
        @test K.purpose(c, :tutor).name == "opus-agent-pdf" && c.tutor_effort == "medium"

        # Settings: written beside the config, applied at once, refused whole when they do not hold.
        K.save_settings!(kb, Dict("tutor" => "deepseek-v4.1-flash", "watch.categories" => "physics.ao-ph, nlin.CD",
                                  "tutor_effort" => "low", "search.keyword" => false))
        @test kb.config.tutor == "deepseek-v4.1-flash" && K.purpose(kb.config, :tutor).name == "deepseek-v4.1-flash"
        # A source's setting: whether Zotero's items are sorted by a model first.
        @test K.current_setting(kb.config, "sources.zotero.prescreen") == true
        K.save_settings!(kb, Dict("sources.zotero.prescreen" => false))
        @test K.current_setting(kb.config, "sources.zotero.prescreen") == false && kb.config.sources["zotero"]["prescreen"] == false
        @test kb.config.watch_categories == ["physics.ao-ph", "nlin.CD"] && !kb.config.search_keyword
        @test K.load_config().tutor_effort == "low"                                  # it is in the file too
        before = read(K.settings_path(), String)
        @test_throws ErrorException K.save_settings!(kb, Dict("tutor" => "nobody"))
        @test read(K.settings_path(), String) == before && kb.config.tutor == "deepseek-v4.1-flash"
        @test_throws ErrorException K.save_settings!(kb, Dict("data_dir" => "/elsewhere"))
        @test_throws ErrorException K.save_settings!(kb, Dict("tutor_effort" => "furious"))
        @test occursin("physics.ao-ph", read(cfg, String)) == false                   # the config file itself is untouched

        # The API, by role.
        sh = K.SharedConfig(base_url = "http://localhost:8800", admins = ["a@x.org"], sign_up = :open, default_role = "Reader")
        mk(email) = K.session_caller(kb, K.start_session!(kb, K.sign_in!(kb, sh, "Campus", email; email, verified = true), sh))
        admin, reader = mk("a@x.org"), mk("r@x.org")
        call(who, method, target, body = nothing) = (r = K.handle(kb, HTTP.Request(method, target, ["Content-Type" => "application/json"],
                                                                                   body === nothing ? UInt8[] : JSON.json(body)), who);
                                                     (r.status, JSON.parse(String(r.body))))
        @test call(reader, "GET", "/api/admin/users")[1] == 403 && call(reader, "GET", "/api/ops")[1] == 403
        @test call(reader, "GET", "/api/config")[1] == 403 && call(reader, "POST", "/api/config", Dict("changes" => Dict()))[1] == 403
        @test call(admin, "POST", "/api/admin/invite", Dict("email" => "new@x.org", "roles" => ["Learner"]))[1] == 200
        s, u = call(admin, "GET", "/api/admin/users")
        @test u["server"]["version"] == string(pkgversion(K))
        @test u["server"]["commit"] == K.SERVER_REVISION[].commit
        @test u["server"]["modified"] == K.SERVER_REVISION[].modified
        @test s == 200 && length(u["users"]) == 2 && only(u["invitations"])["email"] == "new@x.org"
        @test call(admin, "POST", "/api/admin/users/$(admin.user_id)", Dict("disabled" => true))[1] == 400   # not oneself
        @test call(admin, "POST", "/api/admin/users/$(reader.user_id)", Dict("roles" => ["Learner"]))[1] == 200
        @test K.user_roles(kb, reader.user_id) == ["Learner"]

        # Anyone signed in manages their own tokens; an admin sees and revokes everyone's.
        s, t = call(reader, "POST", "/api/me/tokens", Dict("name" => "laptop", "days" => 30))
        @test s == 200 && startswith(t["token"], "zemi_")
        me = call(reader, "GET", "/api/me")[2]
        @test me["accounts"] && only(me["tokens"])["name"] == "laptop" && !haskey(only(me["tokens"]), "token")
        @test only(call(admin, "GET", "/api/admin/tokens")[2]["tokens"])["email"] == "r@x.org"
        # A token cannot make another: one made with it could be wider than itself.
        narrow = K.token_caller(kb, K.create_token!(kb, reader.user_id; name = "read only", permissions = ["read"]).token)
        s, err = call(narrow, "POST", "/api/me/tokens", Dict("name" => "wider"))
        @test s >= 400 && occursin("not with a token", err["error"]) && length(K.tokens(kb; uid = reader.user_id)) == 2
        @test call(admin, "POST", "/api/admin/tokens/$(t["id"])/revoke")[1] == 200 && K.token_caller(kb, t["token"]) === K.ANONYMOUS

        # A job is its starter's to follow, and everyone's for those with jobs.view.
        mine = task_local_storage(() -> K.start_job(job -> "done", "reader's"), :kb_caller, reader)
        other = mk("o@x.org")
        @test call(reader, "GET", "/api/jobs/$(mine.id)")[1] == 200 && call(admin, "GET", "/api/jobs/$(mine.id)")[1] == 200
        @test call(other, "GET", "/api/jobs/$(mine.id)")[1] == 404
        # Without a project, the people listed are those of the projects one sees, not every account.
        @test !any(p -> p["id"] == "a@x.org", call(other, "GET", "/api/tasks/people")[2])
        # Nor are others found by what is typed after `@`.
        person(c) = any(r -> r["kind"] == "person" && r["target"] == "a@x.org", call(c, "GET", "/api/tasks/references?q=a")[2])
        @test !person(other) && person(admin)

        # Operations, and the configuration through the API.
        s, ops = call(admin, "GET", "/api/ops")
        @test s == 200 && haskey(ops["health"], "uptime_seconds") && haskey(ops["health"], "site") && ops["metrics"] isa Vector
        j = K.start_job(job -> (while !K.cancelled(job); sleep(0.05); end; "stopped"), "a long job")
        @test call(admin, "POST", "/api/jobs/$(j.id)/cancel")[1] == 200
        timedwait(() -> j.status != :running, 5)
        @test j.status == :cancelled && j.result == "stopped"
        s, conf = call(admin, "GET", "/api/config")
        @test s == 200 && any(x -> x["key"] == "tutor" && x["value"] == "deepseek-v4.1-flash", conf["settings"])
        @test call(admin, "POST", "/api/config", Dict("changes" => Dict("analyst" => "deepseek-v4.1-flash")))[1] == 200
        @test kb.config.analyst == "deepseek-v4.1-flash"
        @test any(e -> e.action == "config" && e.detail["changes"]["analyst"] == "deepseek-v4.1-flash", K.audit_log(kb))
        close(kb)
    end
end

@zset "nobody locks everyone out" begin
    kb = open_kb(temp_config())
    K.ensure_roles!(kb)
    sh = shared_config(sign_up = :open, default_role = "Reader")
    boss = K.sign_in!(kb, sh, "Campus", "b"; email = "boss@example.org", verified = true)
    other = K.sign_in!(kb, sh, "Campus", "o"; email = "o@example.org", verified = true)
    # The only admin can neither drop the role, nor be disabled, nor have Admin stripped or removed.
    @test_throws ErrorException K.set_roles!(kb, boss, ["Reader"])
    @test_throws ErrorException K.set_disabled!(kb, boss, true)
    @test_throws ErrorException K.save_role!(kb, "Admin"; permissions = ["read"])
    @test_throws ErrorException K.delete_role!(kb, "Admin")
    @test K.user_roles(kb, boss) == ["Admin"]                                   # nothing was changed
    # With a second admin, either may step down.
    K.set_roles!(kb, other, ["Admin"])
    K.set_roles!(kb, boss, ["Reader"])
    @test K.user_roles(kb, boss) == ["Reader"]
    # An email the config names as an admin gets the role back on signing in.
    K.sign_in!(kb, sh, "Campus", "b")
    @test "Admin" in K.user_roles(kb, boss)
    close(kb)
end

@zset "a service before its first admin" begin
    kb = open_kb(temp_config())
    K.ensure_roles!(kb)
    sh = shared_config(sign_up = :open, default_role = "Reader", admins = String[])
    a = K.sign_in!(kb, sh, "Campus", "a"; email = "a@example.org", verified = true)
    K.set_roles!(kb, a, ["Learner"])                     # no admin to lose, so roles can change
    @test K.user_roles(kb, a) == ["Learner"]
    close(kb)
end

@zset "the first admin, named from the server" begin
    sh = shared_config(base_url = "https://kb.example.org", admins = String[])
    kb = open_kb(temp_config(shared = sh))
    K.ensure_roles!(kb)
    # Nobody named in the config, nobody with an admin's account or invitation: nobody could ever
    # administer the service, so it does not start, and says how to name one.
    why = K.admin_problem(kb)
    @test occursin("zemi admin", why) && occursin("[shared] admins", why)
    @test K.admin_cli(kb, String[]) == [why]
    @test_throws "Nobody can administer" K.serve_shared(; kb, site = false)

    # Named from the server: invited as an admin, whose first sign-in with any provider makes them one.
    @test K.admin_cli(kb, ["ada@example.org"]) ==
          ["ada@example.org is invited as an admin: signing in at https://kb.example.org with any of its providers makes them one."]
    @test K.admin_problem(kb) == "" && K.admin_cli(kb, String[]) == ["Invited: ada@example.org"]
    ada = K.sign_in!(kb, sh, "GitHub", "g1"; email = "Ada@example.org", verified = true)
    @test K.user_roles(kb, ada) == ["Admin"] && K.admin_cli(kb, String[]) == ["Account: ada@example.org"]

    # The way back in: an account that lost the role and was disabled gets both back.
    K.invite!(kb, "rowan@example.org"; roles = ["Admin"], by = ada)
    rowan = K.sign_in!(kb, sh, "Campus", "r1"; email = "rowan@example.org", verified = true)
    K.set_roles!(kb, ada, ["Reader"])
    K.set_disabled!(kb, ada, true)
    @test K.make_admin!(kb, " ADA@example.org ") == :granted
    @test "Admin" in K.user_roles(kb, ada) && !only(filter(u -> u.id == ada, K.users(kb))).disabled

    # A disabled admin, or another role that may manage people, counts as one only while enabled.
    K.set_roles!(kb, ada, ["Reader"])
    K.save_role!(kb, "Steward"; permissions = ["read", "users.manage"])
    K.set_roles!(kb, rowan, ["Steward"])
    @test K.admin_problem(kb) == "" && "Account: rowan@example.org" in K.admin_cli(kb, String[])
    K.execute!(kb, "UPDATE users SET disabled = 1 WHERE id = ?", (rowan,))       # past keeping_an_admin, as a restore might
    @test occursin("Nobody can administer", K.admin_problem(kb))

    # Not for one person's knowledge base, which has no accounts.
    mine = open_kb(temp_config())
    @test_throws "base_url is not set" K.admin_cli(mine, ["ada@example.org"])
    close(mine); close(kb)

    # An admin named in the config is enough, and so is signing in on this machine, whose first sign-in is one.
    named = open_kb(temp_config(shared = shared_config()))
    @test K.admin_problem(named) == ""
    close(named)
    local_kb = open_kb(temp_config(shared = shared_config(admins = String[])))
    K.ensure_roles!(local_kb)
    K.LOCAL_SIGN_IN[] = true
    try
        @test K.admin_problem(local_kb) == ""
    finally
        K.LOCAL_SIGN_IN[] = false
    end
    close(local_kb)
end

@zset "nobody demotes themselves" begin
    kb = open_kb(temp_config())
    K.ensure_roles!(kb)
    sh = shared_config(sign_up = :open, default_role = "Reader", admins = String[])
    a = K.sign_in!(kb, sh, "Campus", "a"; email = "a@example.org", verified = true)
    b = K.sign_in!(kb, sh, "Campus", "b"; email = "b@example.org", verified = true)
    K.set_roles!(kb, a, ["Admin"]); K.set_roles!(kb, b, ["Admin"])
    # Even with another admin, nobody takes their own administration away; another admin can.
    @test_throws ErrorException K.set_roles!(kb, a, ["Reader"]; by = a)
    K.save_role!(kb, "Steward"; permissions = ["read", "users.manage"])
    K.set_roles!(kb, a, ["Steward"]; by = b)
    @test_throws ErrorException K.save_role!(kb, "Steward"; permissions = ["read"], by = a)
    @test_throws ErrorException K.delete_role!(kb, "Steward"; by = a)
    @test K.user_roles(kb, a) == ["Steward"]
    K.delete_role!(kb, "Steward"; by = b)                                        # b may
    @test isempty(K.user_roles(kb, a))
    close(kb)
end

@zset "embedding layers from the Configuration page" begin
    dir = mktempdir()
    cfg = joinpath(dir, "config.toml")
    write(cfg, """data_dir = "$(joinpath(dir, "data"))"\ncollection_prefix = "zemi_test"\nsummarizer = "deepseek-v4.1-flash"\n""")
    withenv("ZEMI_CONFIG" => cfg) do
        kb = open_kb(K.load_config())
        @test K.model_slug("qwen3-embedding:4b") == "qwen3-4b" && K.model_slug("nomic-embed-text") == "nomic"
        j = K.layers_json(kb)
        qwen = only(m for m in j["models"] if m["model"] == "qwen3-embedding:4b" && m["url"] == "")
        @test Set(l["kind"] for l in qwen["layers"]) == Set(["paper", "section", "chunk", "section-summary", "paper-summary"])
        @test any(l -> l["name"] == "section-summary-qwen3-4b" && l["source"] == "default", qwen["layers"])

        # Keep qwen's text layers and its paper summaries, drop the rest, and add a model for chunks.
        models = [Dict("model" => "qwen3-embedding:4b", "query_prefix" => K.qwen_query_prefix(),
                       "layers" => [Dict("kind" => "paper"), Dict("kind" => "section"), Dict("kind" => "paper-summary", "source" => "default")]),
                  Dict("model" => "all-minilm", "layers" => [Dict("kind" => "chunk", "trial" => true)])]
        K.save_layers!(kb, models)
        names = [l.name for l in kb.config.layers]
        @test names == ["paper-qwen3-4b", "section-qwen3-4b", "paper-summary-qwen3-4b", "chunk-all-minilm"]   # kept, kept, kept, new
        @test only(l for l in kb.config.layers if l.name == "chunk-all-minilm").trial
        @test only(l for l in kb.config.layers if l.name == "paper-summary-qwen3-4b").source == "deepseek-v4.1-flash"
        @test all(in(Set(names)), kb.config.search_layers)                      # no default search layer left behind
        @test [l.name for l in K.load_config().layers] == names                  # in the settings file
        @test_throws ErrorException K.save_layers!(kb, [])                       # at least one layer
        @test_throws ErrorException K.save_layers!(kb, [Dict("model" => "m", "layers" => [Dict("kind" => "everything")])])
        # A key read from this machine is the config file's to name: it is sent to the layer's address.
        for key in ("file:~/.ssh/id_ed25519", "env:CLAUDE_CODE_OAUTH_TOKEN", "opencode")
            @test_throws "Not permitted" K.save_layers!(kb, [Dict("model" => "m", "url" => "https://elsewhere.example", "key" => key,
                                                                  "layers" => [Dict("kind" => "chunk")])])
        end
        @test [l.name for l in kb.config.layers] == names                        # nothing changed by refused saves
        close(kb)
    end
end

@zset "serving one person's knowledge base" begin
    HTTP, JSON = K.HTTP, K.JSON
    kb = open_kb(temp_config())
    c = kb.config
    K.build_site!(c; build = (out, log) -> (mkpath(joinpath(out, "1")); write(joinpath(out, "1", "index.html"), "home"); write(log, "")))
    key = K.local_key(c)
    keyed = ["Cookie" => "$(K.local_cookie())=$key"]
    req(method, target; headers = Pair{String,String}[], body = "") = K.respond_service(kb, HTTP.Request(method, target, [keyed; headers], body); shared = false)
    # Only with its key, kept where only its owner reads it: other accounts on the machine reach its port too.
    bare(method, target; headers = Pair{String,String}[]) = K.respond_service(kb, HTTP.Request(method, target, headers); shared = false)
    @test filemode(K.local_key_path(c)) & 0o077 == 0
    @test bare("GET", "/api/status").status == 401 && K.JSON.parse(String(bare("GET", "/api/status").body))["locked"]
    @test bare("GET", "/").status == 401 && occursin("zemi open", String(bare("GET", "/").body))
    @test bare("GET", "/api/status"; headers = ["Cookie" => "$(K.local_cookie())=wrong"]).status == 401
    @test bare("GET", "/api/status"; headers = ["Authorization" => "Bearer $key"]).status == 200
    @test bare("GET", "/favicon.ico").status != 401
    # The address with the key sets it in the browser, and leads to the same page without it.
    r = bare("GET", "/papers/x?key=$key&a=1")
    @test r.status == 302 && HTTP.header(r, "Location") == "/papers/x?a=1" &&
          occursin("$(K.local_cookie())=$key", HTTP.header(r, "Set-Cookie")) && occursin("HttpOnly", HTTP.header(r, "Set-Cookie"))
    @test K.local_key(c) == key == strip(read(K.local_key_path(c), String))
    # Sent on to the development server, on this machine only.
    r = bare("GET", "/?key=$key&to=$(HTTP.escapeuri("http://localhost:5173/"))")
    @test r.status == 302 && HTTP.header(r, "Location") == "http://localhost:5173/"
    @test HTTP.header(bare("GET", "/?key=$key&to=https://evil.example/"), "Location") == "/"
    @test HTTP.header(bare("GET", "/?key=$key&to=//evil.example/"), "Location") == "/"
    @test K.local_link(c, 8000; to = "http://localhost:5173") == "http://localhost:8000/?key=$key&to=http%3A%2F%2Flocalhost%3A5173"
    # Approving a client asks for the key, which zemi open gives the default browser.
    @test occursin("reload this page", String(bare("GET", "/oauth/authorize?client_id=x").body))
    # The site and the API, with no signing in; the person running it may do everything.
    # No other site's page reads its answers, nor reaches it through a name of its own pointed here.
    @test !HTTP.hasheader(req("GET", "/api/status"), "Access-Control-Allow-Origin")
    @test req("GET", "/api/status"; headers = ["Host" => "evil.example:8000"]).status == 403
    @test req("GET", "/api/status"; headers = ["Host" => "localhost:8000"]).status == 200
    @test String(req("GET", "/").body) == "home"
    s = JSON.parse(String(req("GET", "/api/status").body))
    @test s["me"]["via"] == "local" && "config.edit" in s["me"]["permissions"] && s["build"] == K.SITE.id
    # Changes only from this machine's pages, with the API's header; no signing in at all.
    add = JSON.json(Dict("arxiv" => "2609.00002", "read" => false))
    @test req("POST", "/api/documents"; headers = ["X-Zemi" => "1", "Origin" => "https://evil.example"], body = add).status == 403
    @test req("GET", "/auth/sign-in").status == 404
    close(kb)

    # What the site is built from: a page of the content edited changes it; what builds write does not.
    c = temp_config()
    mkpath(K.content_path(c, "pages")); write(K.content_path(c, "pages", "page.md"), "x")
    before = K.source_signature(c)
    mkpath(K.slate_dir(c)); write(joinpath(K.slate_dir(c), "out.html"), "y")
    @test K.source_signature(c) == before
    sleep(1.1); write(K.content_path(c, "pages", "page.md"), "z")
    @test K.source_signature(c) != before
end

@zset "zemi dev" begin
    # What the pages are written by: the build script and the checkout's own pages, not the pages
    # written into it or its components; and the package's code.
    pkg = mktempdir()
    docs = joinpath(pkg, "docs")
    for d in (joinpath(docs, "src", "generated"), joinpath(docs, "src", "components"), joinpath(pkg, "src")) mkpath(d) end
    write(joinpath(docs, "make.jl"), ""); write(joinpath(docs, "src", "page.md"), ""); write(joinpath(pkg, "src", "a.jl"), "")
    w = K.dev_sources(docs)
    site, code = w.site(), w.code()
    sleep(1.1)
    write(joinpath(docs, "src", "generated", "kb.md"), "written by the build"); write(joinpath(docs, "src", "components", "KBX.vue"), "")
    @test w.site() == site
    write(joinpath(docs, "src", "page.md"), "edited")
    @test w.site() > site && w.code() == code
    write(joinpath(pkg, "src", "a.jl"), "edited")
    @test w.code() > code
    # Its development server is held to its port: one taken stops it before it starts.
    port, held = K.Sockets.listenany(K.Sockets.localhost, 18500)
    try
        @test_throws "is in use" K.start_dev_server!(temp_config(); port = Int(port))
    finally
        close(held)
    end
    # The server's process group ends once the process that started it is gone, without stopping it.
    if !Sys.iswindows()
        dir = mktempdir()
        child = joinpath(dir, "child.jl")
        write(child, K.ENDS_WITH_PARENT * "run(`sleep 60`)\n")
        julia = Base.julia_cmd()
        inner = join(Base.shell_escape.([julia.exec; "--startup-file=no"; child]), " ")
        middle = "p = run(Cmd(`$inner \$(getpid())`; detach = true); wait = false); println(getpid(p))"
        pid = parse(Int, readchomp(`$julia --startup-file=no -e $middle`))
        alive(p) = ccall(:kill, Cint, (Cint, Cint), p, 0) == 0
        deadline = time() + 90                 # a new Julia process starts slowly on a busy machine
        while alive(pid) && time() < deadline
            sleep(0.5)
        end
        @test !alive(pid)
        alive(pid) && ccall(:kill, Cint, (Cint, Cint), -pid, 9)
    end
    # The pages folder's copies of the checkout's components and theme styles become links to them.
    docs = mktempdir(); md = mktempdir()
    for d in (joinpath(docs, "src", "components"), joinpath(docs, "src", ".vitepress", "theme"), joinpath(md, "components"),
              joinpath(md, ".vitepress", "theme"))
        mkpath(d)
    end
    write(joinpath(docs, "src", "components", "KBX.vue"), "<template/>"); write(joinpath(md, "components", "KBX.vue"), "old copy")
    write(joinpath(docs, "src", ".vitepress", "theme", "overrides.css"), "a {}")
    write(joinpath(md, "components", "Theirs.vue"), "a component of the theme's own")
    K.link_sources!(docs, md)
    @test islink(joinpath(md, "components", "KBX.vue")) && read(joinpath(md, "components", "KBX.vue"), String) == "<template/>"
    @test islink(joinpath(md, ".vitepress", "theme", "overrides.css")) && !islink(joinpath(md, "components", "Theirs.vue"))
    # The service worker too, among the public files at the root, as a page registers it from its own origin.
    @test readlink(joinpath(md, "public", "zemi-sw.js")) == K.SERVICE_WORKER
    # Linking again picks up a component added since, and leaves the links in place alone.
    write(joinpath(docs, "src", "components", "KBNew.vue"), "<template/>")
    made = lstat(joinpath(md, "components", "KBX.vue")).ctime
    sleep(1.1)
    K.link_sources!(docs, md)
    @test islink(joinpath(md, "components", "KBNew.vue")) && lstat(joinpath(md, "components", "KBX.vue")).ctime == made
    # Pages are the development server's; the API stays here, and its pages may make changes.
    sh = shared_config(base_url = "http://localhost:8800")
    kb = open_kb(temp_config(shared = sh))
    K.DEV_URL[] = "http://localhost:5173"
    try
        r = K.respond_service(kb, K.HTTP.Request("GET", "/projects#KB", ["Cookie" => "$(K.local_cookie())=$(K.local_key(kb.config))"]); shared = false)
        @test r.status == 302 && K.HTTP.header(r, "Location") == "http://localhost:5173/projects#KB"
        req(origin) = K.HTTP.Request("POST", "/api/tasks", ["Origin" => origin, "X-Zemi" => "1"])
        @test K.shared_write_allowed(sh, req("http://localhost:5173")) && K.shared_write_allowed(sh, req("http://localhost:8800"))
        @test !K.shared_write_allowed(sh, req("https://evil.example"))
        # Writing the knowledge base's pages again says which files changed: all at first, then only
        # one edited since, and a page of a removed paper as removed.
        src, pub = mktempdir(), mktempdir()
        written, removed = K.diff_site_pages!(kb, src, pub)
        @test "kb/index.md" in written && isempty(removed)
        index = joinpath(src, "kb", "index.md")
        gone = joinpath(src, "kb", "papers", "gone.md")
        write(index, "edited"); mkpath(dirname(gone)); write(gone, "a removed paper")
        written, removed = K.diff_site_pages!(kb, src, pub)
        @test "kb/index.md" in written && !("kb/timeline.md" in written)
        @test removed == ["kb/papers/gone.md"] && read(index, String) != "edited"
        # In the development server's pages, the folders are links and the files copies, where they differ.
        to = mktempdir()
        @test K.link_public!(pub, to) > 0 && K.link_public!(pub, to) == 0
        @test all(e -> isdir(joinpath(pub, e)) ? islink(joinpath(to, e)) : !islink(joinpath(to, e)), readdir(pub))
        mkpath(joinpath(to, "stale")); write(joinpath(to, "stale", "x.json"), "{}")
        mkpath(joinpath(pub, "stale"))
        @test K.link_public!(pub, to) == 1 && islink(joinpath(to, "stale"))          # a copied folder becomes a link
        # Pages whose sources are gone are removed, an emptied folder with them; the rest stay.
        md = mktempdir()
        mkpath(joinpath(md, "kb", "papers")); mkpath(joinpath(md, "generated", "kb"))
        write(joinpath(md, "kb", "index.md"), "kept"); write(joinpath(md, "kb", "papers", "gone.md"), "")
        write(joinpath(md, "generated", "kb", "old.md"), ""); write(joinpath(md, "other.md"), "not the knowledge base's")
        @test K.prune_pages!(src, md) == 2
        @test isfile(joinpath(md, "kb", "index.md")) && !isdir(joinpath(md, "generated")) && isfile(joinpath(md, "other.md"))
    finally
        K.DEV_URL[] = ""
        close(kb)
    end
    @test !K.shared_write_allowed(sh, K.HTTP.Request("POST", "/api/tasks", ["Origin" => "http://localhost:5173", "X-Zemi" => "1"]))
end

@zset "the build served" begin
    c = temp_config()
    @test K.current_site(c) === nothing
    old, new = (joinpath(K.builds_dir(c), id, "1") for id in ("20261001T000000", "20261002T000000"))
    mkpath(old); mkpath(new)
    # Named in a file, relative to the site's folder, which a switch replaces in one step.
    K.switch_site!(c, old)
    @test K.current_site(c) == old && read(K.current_file(c), String) == "builds/20261001T000000/1"
    K.switch_site!(c, new)
    @test K.current_site(c) == new && !ispath(K.current_file(c) * ".new")
    # A link to it, as earlier versions made, is read, and the next switch replaces it with the file.
    rm(K.current_file(c))
    symlink(old, K.current_file(c))
    @test K.current_site(c) == old
    K.switch_site!(c, new)
    @test !islink(K.current_file(c)) && K.current_site(c) == new
end

@zset "links" begin
    dir = realpath(mktempdir())
    write(joinpath(dir, "paper.pdf"), "%PDF")
    mkpath(joinpath(dir, "notes"))
    K.link_file(joinpath(dir, "paper.pdf"), joinpath(dir, "linked.pdf"))
    @test read(joinpath(dir, "linked.pdf"), String) == "%PDF"
    # A folder is linked by its absolute path, as a junction needs on Windows.
    cd(() -> K.link_dir("notes", joinpath(dir, "linked")), dir)
    @test isabspath(readlink(joinpath(dir, "linked"))) && isdir(joinpath(dir, "linked"))
    @test K.link_target(joinpath(dir, "linked")) == joinpath(dir, "notes")
    symlink(joinpath(dir, "notes") * "/", joinpath(dir, "slashed"))
    @test K.link_target(joinpath(dir, "slashed")) == joinpath(dir, "notes")
end

@zset "home folder paths" begin
    @test K.expand_home("~") == homedir()
    @test K.expand_home("~/papers/a.pdf") == joinpath(homedir(), "papers/a.pdf")
    @test K.expand_home("~\\papers") == joinpath(homedir(), "papers")
    @test K.expand_home("~ada/x") == "~ada/x" && K.expand_home("data") == "data"
    # Free space where a folder would be: its nearest existing folder's, for a relative path too.
    @test K.disk_free(joinpath("no", "such", "folder")) > 0
    @test isabspath(K.ollama_store())
    # A folder written with / and in the system's separators is the same folder.
    @test K.xdg_home("ZEMI_TEST_UNSET", ".local/share") == joinpath(homedir(), ".local", "share")
    @test K.same_path(joinpath(homedir(), ".local/share", "zemi"), joinpath(homedir(), ".local", "share", "zemi", ""))
    @test !K.same_path(joinpath(homedir(), "a"), joinpath(homedir(), "b"))
    @test K.slash_relpath(joinpath(homedir(), "site", "code", "x", "index"), joinpath(homedir(), "site")) == "code/x/index"
    # Folders named for a codebase, on any system, and written one way.
    @test all(K.is_folder, ["/srv/code", "~/code", "~", "./code", "..", "C:\\Users\\ada\\code", "D:/code", "\\\\server\\share"])
    @test !any(K.is_folder, ["code-orbits", "https://example.org/a.git", "orbits"])
    dir = mktempdir()
    @test K.full_folder(dir * "/") == K.full_folder(dir) == normpath(abspath(dir))
    @test K.full_folder(joinpath(dir, "a", "..", "b")) == joinpath(K.full_folder(dir), "b")
    # A codebase's files are read wherever its folder is, in the system's separators.
    mkpath(joinpath(dir, "src")); write(joinpath(dir, "src", "a.jl"), "f() = 1\n"); write(joinpath(dir, "notes.md"), "# Notes\n")
    @test K.code_files(dir) == ["notes.md", "src/a.jl"]
    @test K.readable_file(dir, "src/a.jl") && !K.readable_file(dir, "src")
end

@zset "git's errors" begin
    # A folder git will not read: the error is git's own.
    dir = mktempdir()
    mkpath(joinpath(dir, ".git"))
    @test_throws r"git in .*: fatal: not a git repository" K.code_files(dir)
end

@zset "processes" begin
    p = run(`$(Base.julia_cmd()) --startup-file=no -e "sleep(60)"`; wait = false)
    pid = getpid(p)
    @test K.pid_alive(pid) && !K.pid_alive(0)
    file = joinpath(mktempdir(), "test.pid")
    write(file, string(pid))
    K.reap_pid_file!(file; matches = _ -> true, what = "test", seconds = 5)
    wait(p)
    @test !K.pid_alive(pid) && !isfile(file)
end

@zset "the site's environment starts from the manifest the docs come with" begin
    docs, env = mktempdir(), mktempdir()
    versioned = "Manifest-v$(VERSION.major).$(VERSION.minor).toml"
    # Without one, the environment is left as it is, to be resolved.
    write(joinpath(env, "Manifest.toml"), "old")
    @test !K.seed_docs_manifest!(env; docs) && read(joinpath(env, "Manifest.toml"), String) == "old"
    # With one, it is the environment's only manifest, whichever name it has.
    write(joinpath(docs, "Manifest.toml"), "shipped")
    write(joinpath(env, versioned), "stale")
    @test K.seed_docs_manifest!(env; docs)
    @test read(joinpath(env, "Manifest.toml"), String) == "shipped" && !isfile(joinpath(env, versioned))
    write(joinpath(docs, versioned), "shipped for this Julia")
    @test K.seed_docs_manifest!(env; docs)
    @test read(joinpath(env, versioned), String) == "shipped for this Julia" && !isfile(joinpath(env, "Manifest.toml"))
end

@zset "old site builds are removed" begin
    # The builds that built (each with its record) are kept, the newest two and the one served; one that
    # failed goes, its leftover sources too, and one newer than them all, running still, stays.
    c = temp_config()
    b = K.builds_dir(c)
    ids = ["20261001T000000", "20261002T000000", "20261003T000000", "20261004T000000", "20261005T000000", "20261006T000000"]
    foreach(id -> (mkpath(joinpath(b, id, "1")); write(joinpath(b, id * ".log"), "")), ids)
    foreach(i -> write(joinpath(b, ids[i] * ".json"), "{}"), (1, 2, 4, 5))
    mkpath(joinpath(b, "node_modules")); mkpath(joinpath(b, ids[3] * ".docs")); mkpath(joinpath(b, ids[6] * ".docs"))
    K.switch_site!(c, joinpath(b, ids[1], "1"))                           # an old build is the one served
    K.prune_builds!(c)
    @test sort(filter(d -> !endswith(d, ".log") && !endswith(d, ".json"), readdir(b))) ==
          [ids[1], ids[4], ids[5], ids[6], ids[6] * ".docs", "node_modules"]
    @test !isfile(joinpath(b, ids[2] * ".log")) && !isfile(joinpath(b, ids[3] * ".log")) && isfile(joinpath(b, ids[6] * ".log"))
end

@zset "site builds a run leaves behind" begin
    c = temp_config()
    mkpath(K.builds_dir(c))
    file = K.build_pid_file(K.builds_dir(c))
    # A build records its process while it runs, and its output is logged.
    io = IOBuffer()
    @test K.run_logged(`sh -c "sleep 0.5; cat $file; echo; echo built"`, io; pid_file = file)
    log = String(take!(io))
    @test occursin("built", log) && tryparse(Int, strip(split(log, '\n')[1])) !== nothing && !isfile(file)
    # One left running by an earlier run is stopped, with what it started; a process that has since
    # taken its number is not.
    child = tempname()
    stale = run(Cmd(`bash -c "sleep 60 & echo \$! > $child; exec -a 'julia docs/make.jl' sleep 60"`; detach = true); wait = false)
    timedwait(() -> isfile(child) && !isempty(read(child, String)), 5)
    write(file, string(getpid(stale)))
    K.reap_stale_build!(c)
    alive(pid) = success(pipeline(`kill -0 $pid`; stderr = devnull))
    @test timedwait(() -> process_exited(stale), 15) == :ok && !alive(parse(Int, strip(read(child, String)))) && !isfile(file)
    other = run(`sleep 60`; wait = false)
    write(file, string(getpid(other)))
    K.reap_stale_build!(c)
    @test !process_exited(other) && !isfile(file)
    kill(other)
end

@zset "MCP through the service's Kaimon" begin
    HTTP, JSON = K.HTTP, K.JSON
    sh = shared_config(kaimon_port = 0)
    kb = open_kb(temp_config(shared = sh))
    K.ensure_roles!(kb)
    boss = K.sign_in!(kb, sh, "Campus", "b"; email = "boss@example.org", verified = true)
    K.invite!(kb, "reader@example.org"; roles = ["Reader"], by = boss)
    K.invite!(kb, "curator@example.org"; roles = ["Curator"], by = boss)
    reader = K.sign_in!(kb, sh, "Campus", "r"; email = "reader@example.org", verified = true)
    curator = K.sign_in!(kb, sh, "Campus", "c"; email = "curator@example.org", verified = true)

    # Its own directories and configuration, with a key kept from one run to the next.
    e = K.prepare_embedded(kb.config)
    cfg = JSON.parsefile(joinpath(e.config_dir, "config.json"))
    @test cfg["mode"] == "strict" && cfg["api_keys"] == [e.key] && cfg["allowed_ips"] == ["127.0.0.1", "::1"]
    @test filemode(joinpath(e.config_dir, "config.json")) & 0o077 == 0 && filemode(e.cache_dir) & 0o077 == 0
    @test K.prepare_embedded(kb.config).key == e.key
    @test K.socket_dir_fits(e.cache_dir)
    deep = K.Config(; data_dir = "/srv/" * repeat("deep/", 20))
    @test startswith(K.embedded_dirs(deep)[2], "/tmp/kbk-") && K.embedded_dirs(deep)[1] == deep.data_dir * "kaimon"
    env = K.embedded_env(e)
    @test env["KAIMON_RESTRICTED"] == "1" && env["KAIMON_CACHE_DIR"] == e.cache_dir && !haskey(env, "JULIA_LOAD_PATH")

    # One left running by an earlier run is stopped before another starts; a process that has since
    # taken its number is not.
    looks_like(port) = run(`bash -c "exec -a 'julia -m Kaimon --headless --port $port' sleep 60"`; wait = false)
    stale, other = looks_like(e.port), run(`sleep 60`; wait = false)
    sleep(0.5)
    @test K.is_embedded_kaimon(getpid(stale), e.port) && !K.is_embedded_kaimon(getpid(stale), e.port + 1)
    write(K.embedded_pid_file(e), string(getpid(stale)))
    K.reap_stale_embedded!(e)
    @test timedwait(() -> process_exited(stale), 5) == :ok && !isfile(K.embedded_pid_file(e))
    write(K.embedded_pid_file(e), string(getpid(other)))
    K.reap_stale_embedded!(e)
    @test !process_exited(other) && !isfile(K.embedded_pid_file(e))
    kill(other)

    # Each token's tools follow its permissions; the tools that read the service's disk are no one's.
    rt = K.create_token!(kb, reader; name = "claude").token
    ct = K.create_token!(kb, curator; name = "claude").token
    narrow = K.create_token!(kb, curator; name = "read only", permissions = ["read"]).token
    @test K.mcp_tools(K.token_caller(kb, rt)) == ["zemi.$t" for t in ("daily", "figure", "figures", "finding", "findings", "library", "media", "milestones", "page", "paper", "papers", "project_chat", "projects", "read", "records", "references", "search",
                                                                          "similar", "status", "task", "task_diff", "task_match", "task_search", "task_status", "task_wait", "tasks")]
    @test "zemi.ingest" in K.mcp_tools(K.token_caller(kb, ct)) && "zemi.job_status" in K.mcp_tools(K.token_caller(kb, ct))
    @test K.mcp_tools(K.token_caller(kb, narrow)) == ["zemi.$t" for t in ("daily", "figure", "figures", "page", "paper", "papers", "read", "records", "references", "search", "similar", "status")]
    @test "zemi.plan" in K.mcp_tools(K.token_caller(kb, ct)) && !("zemi.plan" in K.mcp_tools(K.token_caller(kb, rt)))
    @test !any(t -> occursin(r"add_pdf|ingest_code", t), K.mcp_tools(K.local_caller(kb)))

    # A stand-in for the service's Kaimon, which records what reaches it. Each session it opens has an
    # id of its own; ending one answers `ends[]` (Kaimon may refuse it and keep the session).
    seen = HTTP.Request[]
    opened = Ref(0)
    ends = Ref(200)
    port = 19000 + rand(0:999)
    up = HTTP.serve!("127.0.0.1", port) do r
        push!(seen, r)
        sid = HTTP.header(r, "Mcp-Session-Id", "")
        r.method == "DELETE" && return HTTP.Response(ends[])
        occursin("leaky", String(copy(r.body))) &&
            return HTTP.Response(200, ["Content-Type" => "text/event-stream"],
                "data: " * JSON.json(Dict("jsonrpc" => "2.0", "id" => 1, "result" => Dict("content" => [Dict("type" => "text",
                    "text" => "Knowledge base at /Users/someone/.local/share/kb/kb.sqlite3\nOllama $(kb.config.ollama_url): up\n" *
                              "failed in /home/svc/src/ingest.jl:12, see http://127.0.0.1:9999/x")]))) * "\n\n")
        if occursin("slow", String(copy(r.body)))
            parts = ["data: " * JSON.json(Dict("jsonrpc" => "2.0", "method" => "notifications/progress", "params" => Dict("message" => "Waiting"))) * "\n\n",
                     "data: " * JSON.json(Dict("jsonrpc" => "2.0", "id" => 1, "result" => Dict("content" => [Dict("type" => "text", "text" => "done")]))) * "\n\n"]
            sent = Ref(0)
            return HTTP.Response(200, ["Content-Type" => "text/event-stream"], HTTP.CallbackBody(dst -> begin
                (sent[] += 1) > 2 && return 0
                sent[] == 2 && sleep(3)
                d = Vector{UInt8}(parts[sent[]]); copyto!(dst, 1, d, 1, length(d)); length(d)
            end, () -> nothing))
        end
        occursin("initialize", String(copy(r.body))) &&
            return HTTP.Response(200, ["Content-Type" => "text/event-stream", "Mcp-Session-Id" => "s-$(opened[] += 1)"],
                """data: {"jsonrpc":"2.0","method":"notifications/tools/list_changed"}\n\ndata: {"jsonrpc":"2.0","id":1,"result":{"capabilities":{},"instructions":"Use the Julia REPL."}}\n\n""")
        # Like Kaimon, it lists only the tools a request names as allowed.
        occursin("tools/list", String(copy(r.body))) && occursin("zemi.status", HTTP.header(r, "X-Kaimon-Allowed-Tools", "")) &&
            return HTTP.Response(200, ["Content-Type" => "application/json", "Mcp-Session-Id" => sid],
                                 """{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"zemi.status"}]}}""")
        HTTP.Response(200, ["Content-Type" => "application/json", "Mcp-Session-Id" => sid], """{"jsonrpc":"2.0","id":1,"result":{}}""")
    end
    stand_in = K.EmbeddedKaimon(; port, key = "kaimon_k", config_dir = e.config_dir, cache_dir = e.cache_dir)
    rpc(method; id = 1, params = Dict()) = JSON.json(Dict("jsonrpc" => "2.0", "id" => id, "method" => method, "params" => params))
    # An answer's body: an event stream comes as it arrives, read here in the chunks the server would write.
    function chunks(r)
        r.body isa HTTP.CallbackBody || return [String(copy(r.body))]
        out, buf = String[], Vector{UInt8}(undef, 4096)
        while (n = r.body.read_cb(buf)) > 0
            push!(out, String(buf[1:n]))
        end
        r.body.close_cb()
        return out
    end
    text(r) = join(chunks(r))
    # The body as a server reads it off the socket: bytes of its own.
    post(body; token = ct, sid = "", headers = Pair{String,String}[], upstream = stand_in) =
        K.mcp_response(kb, HTTP.Request("POST", "/mcp", [["Authorization" => "Bearer $token"]; (isempty(sid) ? [] : ["Mcp-Session-Id" => sid]); headers],
                                        Vector{UInt8}(body)); upstream)
    open_session(token) = HTTP.header(post(rpc("initialize"; params = Dict("protocolVersion" => "2025-06-18")); token), "Mcp-Session-Id")
    close_session(token, sid) = K.mcp_response(kb, HTTP.Request("DELETE", "/mcp", ["Authorization" => "Bearer $token", "Mcp-Session-Id" => sid]);
                                               upstream = stand_in)
    empty!(K.MCP_CALLERS)
    try
        @test K.mcp_response(kb, HTTP.Request("POST", "/mcp", [], rpc("tools/list")); upstream = stand_in).status == 401
        @test post(rpc("tools/list"); token = "zemi_nope").status == 401
        @test post(rpc("tools/list"); upstream = nothing).status == 503
        @test K.mcp_response(kb, HTTP.Request("GET", "/mcp", ["Authorization" => "Bearer $ct"]); upstream = stand_in).status == 405
        @test post("[1, 2]").status == 400
        @test JSON.parse(String(post(rpc("ping"; id = 7)).body)) == Dict("jsonrpc" => "2.0", "id" => 7, "result" => Dict())
        @test JSON.parse(String(post(rpc("resources/list")).body))["error"]["code"] == -32601
        @test post(JSON.json(Dict("jsonrpc" => "2.0", "method" => "notifications/progress"))).status == 202
        # Nothing but opening a session goes on without one this token's holder opened: none at all,
        # or one made up (as after a restart, when none are known), is refused before Kaimon sees it.
        @test post(rpc("tools/list")).status == 400
        @test post(rpc("tools/call"; params = Dict("name" => "zemi.task_attach", "arguments" => Dict("ref" => "X-1", "path" => "~/.ssh/id_ed25519")));
                   sid = "s-made-up").status == 404
        @test isempty(seen)                                                    # none of those reached it

        # Clients are told what the knowledge base's tools are for, not what Kaimon is.
        r = post(rpc("initialize"; params = Dict("protocolVersion" => "2025-06-18")))
        events = [JSON.parse(l[7:end]) for l in split(text(r), '\n') if startswith(l, "data: ")]
        @test length(events) == 2 && events[2]["result"]["instructions"] == K.MCP_INSTRUCTIONS
        @test events[1]["method"] == "notifications/tools/list_changed" && HTTP.header(r, "Content-Type") == "text/event-stream"
        @test JSON.parse(String(K.rewrite_messages(K.with_instructions, Vector{UInt8}("""{"id":1,"result":{"capabilities":{}}}"""),
                                                   "application/json")))["result"]["instructions"] == K.MCP_INSTRUCTIONS
        # And the service's icon and web page, in the server's details, which clients show the connection with.
        info = events[2]["result"]["serverInfo"]
        @test [i["sizes"] for i in info["icons"]] == [["64x64"], ["256x256"]] && startswith(info["icons"][1]["src"], "data:image/png;base64,")
        @test info["icons"][2]["src"] == "http://127.0.0.1:8800/apple-touch-icon.png"
        @test info["websiteUrl"] == "http://127.0.0.1:8800"
        s1 = HTTP.header(r, "Mcp-Session-Id")
        @test s1 == "s-1" && K.session_owner(s1).email == "curator@example.org"
        empty!(seen)

        # Passed on with the service's key and the caller's tools, and none of the client's credentials.
        r = post(rpc("tools/list"); sid = s1, headers = ["Origin" => "https://evil.example", "X-Kaimon-Allowed-Tools" => "ex",
                                                          "X-Kaimon-Agent-Id" => "zemi-chat-c1", "Cookie" => "kb_session=x"])
        @test r.status == 200 && HTTP.header(r, "Mcp-Session-Id") == s1
        got = only(seen)
        @test HTTP.header(got, "Authorization") == "Bearer kaimon_k" && HTTP.header(got, "Mcp-Session-Id") == s1
        @test split(HTTP.header(got, "X-Kaimon-Allowed-Tools"), ',') == K.mcp_tools(K.token_caller(kb, ct))
        @test !HTTP.hasheader(got, "Origin") && !HTTP.hasheader(got, "Cookie") && !HTTP.hasheader(got, "X-Kaimon-Agent-Id") && got.target == "/mcp"
        @test JSON.parse(String(copy(got.body)))["method"] == "tools/list"
        empty!(seen)

        # A tool's answer comes back without the serving machine's paths and service addresses.
        r = post(rpc("tools/call"; params = Dict("name" => "zemi.status", "arguments" => Dict("leaky" => true))); sid = s1)
        said = JSON.parse(text(r)[7:end])["result"]["content"][1]["text"]
        @test said == "Knowledge base at [path]\nOllama [embedding service]: up\nfailed in [path], see [local service]"
        empty!(seen)

        # A tool's progress reaches the client while it runs, ahead of its answer.
        t0 = time()
        r = post(rpc("tools/call"; params = Dict("name" => "zemi.task_wait", "arguments" => Dict("slow" => true))); sid = s1)
        @test time() - t0 < 2.0                                    # the answer comes 3 s after the progress
        got = chunks(r)
        @test occursin("notifications/progress", first(got)) && occursin("\"done\"", last(got)) && length(got) == 2
        empty!(seen)

        # A session is its opener's token's: the tools learn from it whom an agent works for (nothing
        # in the call says), and another token, even of the same person, cannot use it.
        post(rpc("tools/call"; params = Dict("name" => "zemi.plan", "arguments" => Dict("project" => "X", "title" => "t"))); sid = s1)
        @test !haskey(JSON.parse(String(copy(only(seen).body)))["params"]["arguments"], "by")
        empty!(seen)
        @test post(rpc("tools/list"); token = rt, sid = s1).status == 404 && isempty(seen)
        @test post(rpc("tools/list"); token = narrow, sid = s1).status == 404 && isempty(seen)
        task_local_storage(:gate_caller, s1) do
            @test K.mcp_person() == "curator@example.org"
        end
        # Ending a session Kaimon keeps leaves it its opener's; one Kaimon ends is forgotten.
        ends[] = 405
        close_session(ct, s1)
        @test K.session_owner(s1).email == "curator@example.org"
        ends[] = 200
        close_session(ct, s1)
        @test !haskey(K.MCP_CALLERS, s1)
        @test post(rpc("tools/list"); sid = s1).status == 404
        empty!(seen)

        # A call to a tool the token does not allow stops here; both are in the audit log.
        sr = open_session(rt)
        empty!(seen)
        r = post(rpc("tools/call"; params = Dict("name" => "zemi_ingest", "arguments" => Dict())); token = rt, sid = sr)
        @test occursin("not among your tools", JSON.parse(String(r.body))["error"]["message"]) && isempty(seen)
        @test post(rpc("tools/call"; params = Dict("name" => "zemi.search", "arguments" => Dict())); token = rt, sid = sr).status == 200
        @test length(seen) == 1
        log = filter(a -> a.action == "mcp.tool", K.audit_log(kb))
        @test [(a.target, a.detail["allowed"]) for a in log][1:2] == [("zemi.search", true), ("zemi_ingest", false)]

        # Kaimon serves the tools once a session it opens lists them.
        @test K.serves_tools(stand_in)
        empty!(seen)

        # Reached through the service, in shared mode only, once its Kaimon serves the tools; while the
        # service starts, a call waits for it rather than being refused.
        K.EMBEDDED[] = stand_in
        @test K.respond_shared(kb, HTTP.Request("POST", "/mcp", ["Authorization" => "Bearer $rt", "Mcp-Session-Id" => sr], rpc("tools/list"))).status == 503
        K.STARTING[] = true
        waiting = Threads.@spawn K.respond_shared(kb, HTTP.Request("POST", "/mcp", ["Authorization" => "Bearer $rt", "Mcp-Session-Id" => sr], rpc("tools/list")))
        sleep(1)
        @test !istaskdone(waiting)
        K.MCP_SERVING[] = true; K.STARTING[] = false
        @test fetch(waiting).status == 200
        @test K.respond_shared(kb, HTTP.Request("POST", "/mcp", ["Authorization" => "Bearer $rt", "Mcp-Session-Id" => sr], rpc("tools/list"))).status == 200
        @test K.respond_service(kb, HTTP.Request("POST", "/mcp", ["Cookie" => "$(K.local_cookie())=$(K.local_key(kb.config))"], rpc("tools/list")); shared = false).status == 405
    finally
        K.EMBEDDED[] = nothing
        K.MCP_SERVING[] = false; K.STARTING[] = false
        close(up)
        close(kb)
        # A temporary data directory's path is too long for sockets, so its cache went to /tmp.
        startswith(e.cache_dir, "/tmp/kbk-") && rm(e.cache_dir; recursive = true, force = true)
    end
end

@zset "OAuth for MCP clients" begin
    HTTP = K.HTTP
    kb = open_kb(temp_config(; shared = shared_config()))
    K.ensure_roles!(kb)
    sh = kb.config.shared
    boss = K.sign_in!(kb, sh, "Campus", "u1"; email = "boss@example.org", verified = true, name = "The Boss")
    serve(method, target; headers = Pair{String,String}[], body = "") =
        K.respond_service(kb, HTTP.Request(method, target, headers, body); shared = true)
    js(r) = K.JSON.parse(String(r.body))
    location(r) = HTTP.header(r, "Location")
    # Discovery: /mcp says where to learn how to sign in, and that names the endpoints.
    r = serve("POST", "/mcp")
    @test r.status == 401 &&
          occursin("resource_metadata=\"http://127.0.0.1:8800/.well-known/oauth-protected-resource/mcp\"", HTTP.header(r, "WWW-Authenticate"))
    @test js(serve("GET", "/.well-known/oauth-protected-resource/mcp"))["authorization_servers"] == ["http://127.0.0.1:8800"]
    meta = js(serve("GET", "/.well-known/oauth-authorization-server"))
    @test meta["token_endpoint"] == "http://127.0.0.1:8800/oauth/token" && meta["code_challenge_methods_supported"] == ["S256"]
    # A client registers its addresses: https to the MCP clients people connect, or http back to this
    # machine. Anyone may register one and name it anything, so no other site gets codes.
    @test serve("POST", "/oauth/register"; body = K.JSON.json(Dict("redirect_uris" => ["http://elsewhere.example/cb"]))).status == 400
    @test serve("POST", "/oauth/register"; body = K.JSON.json(Dict("client_name" => "Claude",
                                                                  "redirect_uris" => ["https://elsewhere.example/cb"]))).status == 400
    @test serve("POST", "/oauth/register"; body = K.JSON.json(Dict("redirect_uris" => ["http://localhost:4567/callback"]))).status == 201
    back = "https://claude.ai/api/mcp/auth_callback"
    reg = serve("POST", "/oauth/register"; body = K.JSON.json(Dict("client_name" => "Claude", "redirect_uris" => [back])))
    @test reg.status == 201
    client = js(reg)["client_id"]
    verifier = "a-verifier-long-enough-for-pkce-0123456789abcdef"
    P = ["response_type" => "code", "client_id" => client, "redirect_uri" => back, "state" => "s1",
         "code_challenge" => K.pkce_challenge(verifier), "code_challenge_method" => "S256"]
    q = HTTP.escapeuri(P)
    @test serve("GET", "/oauth/authorize?" * HTTP.escapeuri([P[1:2]; "redirect_uri" => "https://elsewhere.example/cb"])).status == 400
    @test startswith(location(serve("GET", "/oauth/authorize?" * HTTP.escapeuri([P[1:4]; "code_challenge" => "x"]))), "$back?error=invalid_request")
    # Signed out: to signing in, and back here after.
    r = serve("GET", "/oauth/authorize?$q")
    @test r.status == 302 && startswith(location(r), "/auth/sign-in?return_to=%2Foauth%2Fauthorize")
    # Signed in: the page to approve it, which alone can approve it.
    ck = ["Cookie" => "kb_session=$(K.start_session!(kb, boss, sh))"]
    page = String(serve("GET", "/oauth/authorize?$q"; headers = ck).body)
    @test occursin("Connect Claude", page) && occursin("The Boss", page) && occursin(r"sent back to\s+<b>claude.ai</b>", page)
    # Not while viewing as someone: a client connected then would act for them.
    viewing = K.start_session!(kb, boss, sh)
    K.view_as!(kb, viewing, K.add_test_account!(kb, "Test Reader"; roles = ["Reader"]); caller = K.session_caller(kb, viewing))
    r = serve("GET", "/oauth/authorize?$q"; headers = ["Cookie" => "kb_session=$viewing"])
    @test r.status == 403 && occursin("Stop viewing as", String(r.body))
    r = serve("POST", "/oauth/authorize"; headers = ["Cookie" => "kb_session=$viewing", "Content-Type" => "application/x-www-form-urlencoded"],
              body = HTTP.escapeuri([P; "decision" => "allow"]))
    @test r.status == 403 && occursin("Stop viewing as", String(r.body))
    key = match(r"name=\"form_key\" value=\"([^\"]+)\"", page)[1]
    post(extra...) = serve("POST", "/oauth/authorize"; headers = [ck; "Content-Type" => "application/x-www-form-urlencoded"],
                           body = HTTP.escapeuri([P; collect(extra)]))
    @test post("form_key" => "forged", "decision" => "allow").status == 403
    @test location(post("form_key" => key, "decision" => "deny")) == "$back?error=access_denied&state=s1"
    r = post("form_key" => key, "decision" => "allow")
    code = HTTP.queryparams(HTTP.URI(location(r)))["code"]
    @test startswith(location(r), back) && HTTP.queryparams(HTTP.URI(location(r)))["state"] == "s1"
    # The code, with its verifier, for a token acting for the person; good once.
    token(form) = serve("POST", "/oauth/token"; headers = ["Content-Type" => "application/x-www-form-urlencoded"], body = HTTP.escapeuri(form))
    exchange = ["grant_type" => "authorization_code", "code" => code, "client_id" => client, "redirect_uri" => back]
    bad = token([exchange; "code_verifier" => "wrong"])
    @test bad.status == 400 && js(bad)["error"] == "invalid_grant"
    code = HTTP.queryparams(HTTP.URI(location(post("form_key" => key, "decision" => "allow"))))["code"]
    exchange[2] = "code" => code
    got = js(token([exchange; "code_verifier" => verifier]))
    @test got["token_type"] == "Bearer" && got["expires_in"] == 3600
    @test token([exchange; "code_verifier" => verifier]).status == 400                       # the code is used
    @test K.token_caller(kb, got["access_token"]; mcp = true).user_id == boss
    @test serve("POST", "/mcp"; headers = ["Authorization" => "Bearer $(got["access_token"])"]).status == 503   # past the sign-in; no Kaimon here
    # It is for /mcp: the rest of the API does not take it, whatever its holder may do.
    @test K.token_caller(kb, got["access_token"]) === K.ANONYMOUS
    @test serve("GET", "/api/admin/users"; headers = ["Authorization" => "Bearer $(got["access_token"])"]).status == 401
    t = only(filter(t -> t.name == "Claude (connected)", K.tokens(kb; uid = boss)))
    # Refreshing replaces both secrets; the old ones stop working.
    again = js(token(["grant_type" => "refresh_token", "refresh_token" => got["refresh_token"], "client_id" => client]))
    @test K.token_caller(kb, again["access_token"]; mcp = true).user_id == boss && K.token_caller(kb, got["access_token"]; mcp = true) === K.ANONYMOUS
    @test token(["grant_type" => "refresh_token", "refresh_token" => got["refresh_token"], "client_id" => client]).status == 400
    @test length(filter(t -> t.name == "Claude (connected)", K.tokens(kb; uid = boss))) == 1     # still one connection
    # Revoked under the person's tokens: no more refreshing.
    K.revoke_token!(kb, t.id)
    @test js(token(["grant_type" => "refresh_token", "refresh_token" => again["refresh_token"], "client_id" => client]))["error"] == "invalid_grant"
    close(kb)
end

@zset "signing in on this machine, for trying the service" begin
    HTTP = K.HTTP
    kb = open_kb(temp_config())
    K.ensure_roles!(kb)
    sh = shared_config()                                         # base_url on 127.0.0.1, boss@example.org an admin
    page() = String(K.auth_response(kb, sh, HTTP.Request("GET", "/auth/sign-in"), ["auth", "sign-in"], Dict()).body)
    local_(email; origin = sh.base_url, headers = ["Host" => "127.0.0.1:8800"]) = K.auth_response(kb, sh,
        HTTP.Request("POST", "/auth/local", ["Origin" => origin, "Content-Type" => "application/x-www-form-urlencoded", headers...],
                     "email=$(HTTP.escapeuri(email))&name=Boss&return_to=%2Fprojects"), ["auth", "local"], Dict())
    try
        # Off unless asked for: no form, and nothing answers it.
        @test !occursin("/auth/local", page()) && local_("boss@example.org").status == 404
        K.LOCAL_SIGN_IN[] = true
        @test occursin("action=\"/auth/local\"", page())
        # What it says of who may sign in follows sign-up.
        @test occursin("sign in as anyone invited, or an admin", page()) && occursin("Invitation only.", page())
        opened = string(K.sign_in_page(shared_config(sign_up = :open, default_role = "Reader")))
        @test occursin("sign in as anyone.", opened) && !occursin("Invitation only", opened)
        r = local_("boss@example.org")
        @test r.status == 302 && HTTP.header(r, "Location") == "/projects" && occursin(K.SESSION_COOKIE, HTTP.header(r, "Set-Cookie"))
        @test K.user_roles(kb, only(K.users(kb)).id) == ["Admin"]
        # Invitations still decide who may come in, and the form must be the site's own.
        @test local_("stranger@example.org").status == 400 && length(K.users(kb)) == 1
        @test local_("boss@example.org"; origin = "https://elsewhere.example").status == 403
        # Nor through a proxy, which names whom it forwards for or the public name it was asked for.
        @test local_("boss@example.org"; headers = ["Host" => "127.0.0.1:8800", "X-Forwarded-For" => "203.0.113.9"]).status == 403
        @test local_("boss@example.org"; headers = ["Host" => "127.0.0.1:8800", "Via" => "1.1 Caddy"]).status == 403
        @test local_("boss@example.org"; headers = ["Host" => "kb.example.org"]).status == 403
        # Only for a service on this machine.
        @test K.local_sign_in_problem(sh) == ""
        # With it on, the service is at localhost on its port however often the config is read again.
        @test K.shared_config(Dict{String,Any}("port" => 8811)).base_url == "http://localhost:8811"
        @test occursin("not on localhost", K.local_sign_in_problem(shared_config(base_url = "https://kb.example.org")))
        @test occursin("not this machine only", K.local_sign_in_problem(shared_config(host = "0.0.0.0")))
        @test !K.local_sign_in(shared_config(base_url = "https://kb.example.org"))
        K.LOCAL_SIGN_IN[] = false
        @test K.shared_config(Dict{String,Any}()).base_url == ""
        K.LOCAL_SIGN_IN[] = true
        # With no admin named, the first to sign in is one; the next needs an invitation.
        fresh = open_kb(temp_config()); K.ensure_roles!(fresh)
        none = shared_config(admins = String[])
        post(email) = K.auth_response(fresh, none, HTTP.Request("POST", "/auth/local", ["Origin" => none.base_url, "Host" => "localhost:8800"],
                                                                "email=$(HTTP.escapeuri(email))"), ["auth", "local"], Dict()).status
        @test post("first@example.org") == 302 && K.user_roles(fresh, only(K.users(fresh)).id) == ["Admin"]
        @test post("second@example.org") == 400
        close(fresh)
    finally
        K.LOCAL_SIGN_IN[] = false
        close(kb)
    end
end

@zset "questions between people" begin
    HTTP, JSON = K.HTTP, K.JSON
    kb = open_kb(temp_config())
    K.ensure_roles!(kb)
    sh = shared_config(sign_up = :open, default_role = "Reader")
    account(email, name) = (uid = K.sign_in!(kb, sh, "Campus", email; email, name, verified = true); K.set_roles!(kb, uid, ["Curator"]); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    call(uid, method, target, body = nothing) = (r = K.handle(kb, HTTP.Request(method, target, ["Content-Type" => "application/json"],
                                                                                body === nothing ? UInt8[] : JSON.json(body)), as(uid));
                                                  (r.status, JSON.parse(String(r.body))))
    ada, bea, cy = account("ada@x.org", "Ada"), account("bea@x.org", "Bea"), account("cy@x.org", "Cy")
    call(ada, "POST", "/api/projects", Dict("name" => "Pumps", "key" => "PU"))
    K.set_member!(kb, "PU", "bea@x.org", "contributor")
    K.set_member!(kb, "PU", "cy@x.org", "viewer")
    call(ada, "POST", "/api/tasks", Dict("project" => "PU", "title" => "Test the seals"))
    call(ada, "POST", "/api/tasks/PU-1", Dict("assignee" => "bea@x.org"))
    note(uid, body) = call(uid, "POST", "/api/tasks/PU-1/notes", body)
    asked(uid) = [(q["ref"], q["question"], q["asker"]) for q in call(uid, "GET", "/api/tasks/waiting")[2]["questions"]]
    last_note() = K.task(kb, "PU-1").activity[end]
    # A person asks another by email or name; it waits on them alone, labelled with their name.
    @test note(ada, Dict("kind" => "question", "text" => "Which gasket?", "to" => "Bea"))[1] == 200
    q = last_note()
    @test (q.to_whom, q.to_person, q.to_label, q.by_person, q.state) == ("person", "bea@x.org", "Bea", "ada@x.org", "open")
    @test asked(bea) == [("PU-1", "Which gasket?", "Ada")] && isempty(asked(ada)) && isempty(asked(cy))
    # Ada's question waits on Bea, and Ada sees it among hers waiting for an answer.
    waits_on_others(uid) = [(q["question"], q["to_whom"], q["to_person"]) for q in call(uid, "GET", "/api/tasks/waiting")[2]["asked"]]
    @test waits_on_others(ada) == [("Which gasket?", "person", "bea@x.org")] && isempty(waits_on_others(bea))
    @test note(ada, Dict("kind" => "question", "text" => "Who?", "to" => "nobody@x.org"))[1] == 400
    # Asked back, the question goes to whoever asked; answered, the first waits on Bea again.
    note(bea, Dict("kind" => "question", "text" => "For the inlet or the outlet?", "reply_to" => q.id))
    back = last_note()
    @test (back.to_whom, back.to_person) == ("person", "ada@x.org") && isempty(asked(bea))
    @test asked(ada) == [("PU-1", "For the inlet or the outlet?", "Bea")]
    note(ada, Dict("text" => "The inlet.", "reply_to" => back.id))
    @test asked(bea) == [("PU-1", "Which gasket?", "Ada")] && isempty(asked(ada))
    note(bea, Dict("text" => "The neoprene one.", "reply_to" => q.id))
    @test isempty(asked(bea)) && !any(x -> x[1] == "Which gasket?", waits_on_others(ada))
    answered = call(ada, "GET", "/api/tasks/waiting")[2]["answered"]
    @test [(a["question"], a["answer"], a["answerer"]) for a in answered] == [("Which gasket?", "The neoprene one.", "Bea")]
    # Each names its question's note and its answer's, for the board to open the task at them.
    @test only(answered)["note"] == q.id &&
          only(e for e in K.task(kb, "PU-1").activity if e.id == only(answered)["answer_note"]).text == "The neoprene one."
    # An agent's question goes to the assignee; asked back about a person's question, to that person.
    bot = K.agent("Claude for Ada"; id = "ada@x.org")
    K.note_task!(kb, "PU-1", "Shall I order spares?"; kind = "question", by = bot)
    spares = last_note()
    @test spares.to_person == "bea@x.org" && spares.by_person == "ada@x.org"
    # Asked back, an agent's question goes to the person it works for, who sees the answer too.
    note(bea, Dict("kind" => "question", "text" => "How many?", "reply_to" => spares.id))
    @test (last_note().to_whom, last_note().to_person) == ("person", "ada@x.org") && ("PU-1", "How many?", "Bea") in asked(ada)
    note(ada, Dict("text" => "Two of each.", "reply_to" => last_note().id))
    note(bea, Dict("text" => "Yes, order them.", "reply_to" => spares.id))
    @test ("Shall I order spares?", "Yes, order them.") in [(a["question"], a["answer"]) for a in call(ada, "GET", "/api/tasks/waiting")[2]["answered"]]
    @test call(cy, "POST", "/api/tasks/PU-1/notes", Dict("kind" => "question", "text" => "Can I watch?"))[1] == 403   # a viewer may not
    asked_ada = K.note_task!(kb, "PU-1", "What pressure?"; kind = "question", by = K.person("Ada"; id = "ada@x.org"))
    K.note_task!(kb, "PU-1", "In bar or psi?"; kind = "question", by = bot, reply_to = asked_ada)
    @test last_note().to_person == "ada@x.org"
    # A question to anyone waits on those who may contribute, but not on whoever asked it.
    note(ada, Dict("kind" => "question", "text" => "Anyone free Friday?", "to" => "anyone"))
    @test ("PU-1", "Anyone free Friday?", "Ada") in asked(bea) && !any(x -> x[2] == "Anyone free Friday?", asked(ada))
    @test !any(x -> x[2] == "Anyone free Friday?", asked(cy))
    # Marked resolved, it waits on no one.
    friday = last_note().id
    @test call(bea, "POST", "/api/tasks/PU-1/resolve", Dict("note" => friday))[1] == 200
    @test !any(x -> x[2] == "Anyone free Friday?", asked(bea))
    # A task in review concerns whoever it is assigned to or made it, not everyone who sees it.
    call(bea, "POST", "/api/tasks", Dict("project" => "PU", "title" => "Fit the seals"))
    call(bea, "POST", "/api/tasks/PU-2", Dict("status" => "review"))
    concerned(uid) = Dict(t["ref"] => t["concerns"] for t in call(uid, "GET", "/api/tasks/waiting")[2]["review"])
    @test concerned(bea)["PU-2"] && !concerned(ada)["PU-2"] && !concerned(cy)["PU-2"]
    close(kb)
end

@zset "notifications of what waits on people" begin
    HTTP, JSON = K.HTTP, K.JSON
    # Web Push's encryption, against RFC 8291's example.
    u = K.unb64url
    sender = K.private_key(u("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw"),
                           u("BP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8"))
    @test K.push_encrypt(u("V2hlbiBJIGdyb3cgdXAsIEkgd2FudCB0byBiZSBhIHdhdGVybWVsb24"),
                         u("BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"),
                         u("BTBZMqHH6r4Tts7J_aSIgg"); sender, salt = u("DGv6ra1nlYgDCS1FRnbzlw")) ==
          u("DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN")
    # The VAPID header: a JWT for the push service's origin, signed with the service's key.
    key = K.p256_key()
    h = K.vapid(key, "https://fcm.googleapis.com/fcm/send/abc"; subject = "mailto:zemi@localhost", at = 1000)
    m = match(r"^vapid t=([^.]+)\.([^.]+)\.([^,]+), k=(.+)$", h)
    @test JSON.parse(String(u(m[2]))) == Dict("aud" => "https://fcm.googleapis.com", "exp" => 1000 + 12 * 3600, "sub" => "mailto:zemi@localhost")
    @test u(m[4]) == K.public_point(key)
    # The contact the push services are given: the group's, where the service has no https address.
    @test K.push_subject(K.Config(; contact = "ops@example.org")) == "mailto:ops@example.org"
    der(v) = (v = v[findfirst(!=(0x00), v):end]; v[1] >= 0x80 ? [0x02; UInt8(length(v) + 1); 0x00; v] : [0x02; UInt8(length(v)); v])
    raw = u(m[3])
    sig = (b = [der(raw[1:32]); der(raw[33:64])]; [0x30; UInt8(length(b)); b])
    signed = Vector{UInt8}("$(m[1]).$(m[2])")
    md = ccall((:EVP_MD_CTX_new, K.libcrypto), Ptr{Cvoid}, ())
    pub = K.public_key(K.public_point(key))
    @test ccall((:EVP_DigestVerifyInit, K.libcrypto), Cint, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
                md, C_NULL, ccall((:EVP_sha256, K.libcrypto), Ptr{Cvoid}, ()), C_NULL, pub.ptr) == 1
    @test ccall((:EVP_DigestVerify, K.libcrypto), Cint, (Ptr{Cvoid}, Ptr{UInt8}, Csize_t, Ptr{UInt8}, Csize_t),
                md, sig, length(sig), signed, length(signed)) == 1
    ccall((:EVP_MD_CTX_free, K.libcrypto), Cvoid, (Ptr{Cvoid},), md)
    # Only a known push service's address is sent to.
    @test K.push_endpoint_problem("https://web.push.apple.com/abc") === nothing
    @test K.push_endpoint_problem("http://fcm.googleapis.com/x") == "not https"
    @test K.push_endpoint_problem("https://127.0.0.1:6333/collections") !== nothing

    kb = open_kb(temp_config())
    K.ensure_roles!(kb)
    sh = shared_config(sign_up = :open, default_role = "Reader")
    account(email, name) = (uid = K.sign_in!(kb, sh, "Campus", email; email, name, verified = true); K.set_roles!(kb, uid, ["Curator"]); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    call(uid, method, target, body = nothing) = (r = K.handle(kb, HTTP.Request(method, target, ["Content-Type" => "application/json"],
                                                                                body === nothing ? UInt8[] : JSON.json(body)), as(uid));
                                                  (r.status, JSON.parse(String(r.body))))
    ada, bea, cy = account("ada@x.org", "Ada"), account("bea@x.org", "Bea"), account("cy@x.org", "Cy")
    call(ada, "POST", "/api/projects", Dict("name" => "Pumps", "key" => "PU"))
    K.set_member!(kb, "PU", "bea@x.org", "contributor")
    K.set_member!(kb, "PU", "cy@x.org", "contributor")
    call(ada, "POST", "/api/tasks", Dict("project" => "PU", "title" => "Test the seals"))

    # A browser's subscription, as it hands it over.
    device(name) = Dict("endpoint" => "https://fcm.googleapis.com/fcm/send/$name", "label" => "Chrome on Mac",
                        "keys" => Dict("p256dh" => K.b64url(K.public_point(K.p256_key())), "auth" => K.b64url(rand(UInt8, 16))))
    @test call(bea, "POST", "/api/push/devices", device("bea"))[1] == 200
    @test call(ada, "POST", "/api/push/devices", device("ada"))[1] == 200
    @test call(cy, "POST", "/api/push/devices", merge(device("cy"), Dict("endpoint" => "https://example.org/push")))[1] == 400
    settings = call(bea, "GET", "/api/push")[2]
    @test K.unb64url(settings["key"]) == K.public_point(K.push_key(kb.config)) && length(settings["devices"]) == 1
    @test settings["sections"] == ["proposed", "questions", "answered", "review", "mine"]

    sent = Tuple{String,Dict}[]
    status = Ref(201)
    send(c, d, payload) = (push!(sent, (d.endpoint, JSON.parse(payload))); status[])
    to(name) = [m for (e, m) in sent if endswith(e, "/$name")]
    t0 = time()
    round(dt) = K.notify_round!(kb; at = t0 + dt, send)
    # The first look notes what already waits; nothing is sent of it.
    round(0)
    @test isempty(sent)
    # What newly waits is held a minute, then sent as one notification.
    call(ada, "POST", "/api/tasks/PU-1", Dict("assignee" => "bea@x.org"))
    call(ada, "POST", "/api/tasks/PU-1/notes", Dict("kind" => "question", "text" => "Which gasket?", "to" => "Bea"))
    round(1)
    @test isempty(sent)
    round(70)
    @test length(to("bea")) == 1 && isempty(to("ada"))
    n = only(to("bea"))
    @test n["title"] == "2 things wait on you" && occursin("PU-1 assigned to you", n["body"]) && occursin("Ada: Which gasket?", n["body"])
    question = only(e.id for e in K.task(kb, "PU-1").activity if e.kind == "question")
    @test call(ada, "POST", "/api/tasks/PU-1/notes/$question", Dict("text" => "Which gasket size?"))[1] == 200
    round(71); round(140)
    @test length(to("bea")) == 1                                   # editing the question does not notify Bea again
    # One thing alone says what it is, and opens its task.
    call(ada, "POST", "/api/tasks", Dict("project" => "PU", "title" => "Order spares", "assignee" => "bea@x.org"))
    round(200); round(270)
    @test to("bea")[end]["title"] == "Assigned to you · PU-2" && to("bea")[end]["body"] == "Order spares" &&
          to("bea")[end]["url"] == "/projects#PU-2"
    # A question, or an answer, opens its task at the question.
    @test K.notification(kb.config, [Dict("section" => "questions", "key" => "questions:41", "ref" => "PU-1", "text" => "Which gasket?")])["url"] ==
          "/projects#PU-1/41"
    # What they did themselves is not pushed to them.
    call(bea, "POST", "/api/tasks", Dict("project" => "PU", "title" => "Clean the filter", "assignee" => "bea@x.org"))
    round(300); round(370)
    @test length(to("bea")) == 2
    # Nor anything while they have a board in view: the board shows it.
    K.board_seen!(as(bea); at = t0 + 400)
    call(ada, "POST", "/api/tasks/PU-1/notes", Dict("kind" => "question", "text" => "Which pressure?", "to" => "Bea"))
    round(401); round(500)
    @test length(to("bea")) == 2
    # A board they stop looking at stops counting at once.
    K.board_seen!(as(bea))
    @test K.board_in_view(bea)
    @test call(bea, "POST", "/api/tasks/away")[1] == 200
    @test !K.board_in_view(bea)
    # Only the parts of Waiting on you they chose.
    @test call(bea, "POST", "/api/push/sections", Dict("sections" => ["answered"]))[1] == 200
    @test call(bea, "POST", "/api/push/sections", Dict("sections" => ["everything"]))[1] == 400
    call(ada, "POST", "/api/tasks", Dict("project" => "PU", "title" => "Check the valves", "assignee" => "bea@x.org"))
    round(600); round(670)
    @test length(to("bea")) == 2
    # Work to review goes to whom it concerns: Ada made the task; Cy, also on the project, is not told.
    call(cy, "POST", "/api/push/devices", device("cy"))
    round(700)
    call(bea, "POST", "/api/tasks/PU-1", Dict("status" => "review"))
    round(701); round(770)
    @test to("ada")[end]["title"] == "To review · PU-1" && isempty(to("cy"))
    # The first notification goes to the device just turned on, not to the person's others.
    call(ada, "POST", "/api/push/devices", device("ada-phone"))
    before = length(sent)
    @test K.push_to_person!(kb, ada, Dict("title" => "On"); send, endpoint = "https://fcm.googleapis.com/fcm/send/ada-phone") == 1
    @test length(sent) == before + 1 && endswith(last(sent)[1], "/ada-phone")
    # A device its push service says is gone is dropped.
    status[] = 410
    @test K.push_to_person!(kb, ada, Dict("title" => "On"); send) == 0
    @test isempty(call(ada, "GET", "/api/push")[2]["devices"])
    @test call(ada, "POST", "/api/push/test", Dict("endpoint" => "https://fcm.googleapis.com/fcm/send/ada"))[2]["sent"] == 0
    close(kb)
end

@zset "a client connects to a knowledge base run for one person" begin
    HTTP = K.HTTP
    kb = open_kb(temp_config())
    serve(method, target; headers = Pair{String,String}[], body = "") =
        K.respond_service(kb, HTTP.Request(method, target, ["Host" => "localhost:8000"; headers], body); shared = false)
    js(r) = K.JSON.parse(String(r.body))
    location(r) = HTTP.header(r, "Location")
    owner = ["Cookie" => "$(K.local_cookie())=$(K.local_key(kb.config))"]
    formed = ["Content-Type" => "application/x-www-form-urlencoded"]
    # What a client asks before the owner approves it needs no key: it has none yet.
    @test js(serve("GET", "/.well-known/oauth-authorization-server"))["scopes_supported"] == ["library", "read", "tasks.view", "tasks.edit"]   # no /mcp here
    # Its addresses are where the owner opens it, whose browser holds its key: the development server's,
    # though the server passes the request on naming the service's own host.
    try
        K.DEV_URL[] = "http://localhost:5173"
        meta = js(K.respond_service(kb, HTTP.Request("GET", "/.well-known/oauth-authorization-server", ["Host" => "127.0.0.1:8000"]); shared = false))
        @test meta["authorization_endpoint"] == "http://localhost:5173/oauth/authorize" && meta["issuer"] == "http://localhost:5173"
    finally
        K.DEV_URL[] = ""
    end
    back = "http://127.0.0.1:4567/callback"
    client = js(serve("POST", "/oauth/register"; body = K.JSON.json(Dict("client_name" => "Slate", "redirect_uris" => [back]))))["client_id"]
    verifier = "a-verifier-long-enough-for-pkce-0123456789abcdef"
    P = ["response_type" => "code", "client_id" => client, "redirect_uri" => back, "state" => "s1",
         "code_challenge" => K.pkce_challenge(verifier), "code_challenge_method" => "S256", "scope" => "read"]
    # Approving it is the owner's, whose browser has the key.
    @test serve("GET", "/oauth/authorize?" * HTTP.escapeuri(P)).status == 401
    @test startswith(location(serve("GET", "/oauth/authorize?" * HTTP.escapeuri([P[1:6]; "scope" => "mcp"]); headers = owner)), "$back?error=invalid_scope")
    page = String(serve("GET", "/oauth/authorize?" * HTTP.escapeuri(P); headers = owner).body)
    @test occursin("It would read this knowledge base", page) && occursin("Settings, under Connections", page)
    # Light or dark as the system is, or as the app asking says it is; the theme rides along to the approval.
    @test occursin("prefers-color-scheme:light", page)
    dark = String(serve("GET", "/oauth/authorize?" * HTTP.escapeuri([P; "theme" => "dark"]); headers = owner).body)
    @test occursin("color-scheme:dark;", dark) && !occursin("prefers-color-scheme", dark) && occursin("name=\"theme\" value=\"dark\"", dark)
    @test occursin("color-scheme:light;", String(serve("GET", "/oauth/authorize?" * HTTP.escapeuri([P; "theme" => "light"]); headers = owner).body))
    @test occursin("prefers-color-scheme:light", String(serve("GET", "/oauth/authorize?" * HTTP.escapeuri([P; "theme" => "red"]); headers = owner).body))
    key = match(r"name=\"form_key\" value=\"([^\"]+)\"", page)[1]
    approve(form_key) = serve("POST", "/oauth/authorize"; headers = [owner; formed],
                              body = HTTP.escapeuri([P; ["form_key" => form_key, "decision" => "allow"]]))
    @test approve("not-the-page's").status == 403                         # posted from anywhere but its page
    code = HTTP.queryparams(HTTP.URI(location(approve(key))))["code"]
    t = js(serve("POST", "/oauth/token"; headers = formed,
                 body = HTTP.escapeuri(["grant_type" => "authorization_code", "code" => code, "client_id" => client,
                                        "redirect_uri" => back, "code_verifier" => verifier])))
    @test t["scope"] == "read"
    # The token reads, at the API, and nothing more: no other permission, no page.
    auth = ["Authorization" => "Bearer $(t["access_token"])"]
    @test serve("GET", "/api/bib"; headers = auth).status == 200
    @test serve("GET", "/api/documents"; headers = auth).status == 403            # library
    @test serve("POST", "/api/actions"; headers = auth, body = "{}").status == 403  # paper.manage
    @test serve("GET", "/"; headers = auth).status == 401
    caller = K.token_caller(kb, t["access_token"])
    @test caller.user_id == K.owner(kb).id && caller.permissions == Set(["read"]) && caller.via == :owner
    # It sees what the owner sees: a record of a vault, linked to no project, too.
    K.execute!(kb, "INSERT INTO papers (doc_id, title, added_at, kind, access) VALUES ('rec-note', 'Note', '2026-11-01T00:00:00Z', 'record', 'projects')")
    @test K.document_visible(kb, caller, "rec-note") && isempty(K.hidden_documents(kb, caller))
    @test !K.document_visible(kb, K.ANONYMOUS, "rec-note")
    @test K.library_space(caller) == "people/local"                                # the owner's library, as theirs
    # The owner's connections, and revoking one ends it, its refresh too.
    conn = only(K.owner_tokens(kb))
    @test conn.scope == "read" && occursin("Slate", conn.name) && !conn.revoked
    @test only(js(serve("GET", "/api/connections"; headers = owner)))["id"] == conn.id   # the Configuration page's list
    @test serve("GET", "/api/connections"; headers = auth).status == 403                  # not a client's to see
    @test serve("POST", "/api/connections/$(conn.id)/revoke"; headers = [owner; "X-Zemi" => "1"], body = "{}").status == 200
    @test serve("GET", "/api/bib"; headers = auth).status == 401
    @test serve("POST", "/oauth/token"; headers = formed,
                body = HTTP.escapeuri(["grant_type" => "refresh_token", "refresh_token" => t["refresh_token"], "client_id" => client])).status == 400
    # Reading, the library and the tasks, as a client beside one's notes asks: a token with those alone.
    @test startswith(location(serve("GET", "/oauth/authorize?" * HTTP.escapeuri([P[1:6]; "scope" => "read mcp"]); headers = owner)), "$back?error=invalid_scope")
    both = [P[1:6]; "scope" => "read library tasks.view"]
    page = String(serve("GET", "/oauth/authorize?" * HTTP.escapeuri(both); headers = owner).body)
    @test occursin("read and write your library's files", page) && occursin("It would read this knowledge base", page)
    @test occursin("the tasks and findings of your projects", page)
    allowed = serve("POST", "/oauth/authorize"; headers = [owner; formed], body = HTTP.escapeuri([both;
                    ["form_key" => match(r"name=\"form_key\" value=\"([^\"]+)\"", page)[1], "decision" => "allow"]]))
    t3 = js(serve("POST", "/oauth/token"; headers = formed,
                  body = HTTP.escapeuri(["grant_type" => "authorization_code", "code" => HTTP.queryparams(HTTP.URI(location(allowed)))["code"],
                                         "client_id" => client, "redirect_uri" => back, "code_verifier" => verifier])))
    @test t3["scope"] == "library read tasks.view"
    a3 = ["Authorization" => "Bearer $(t3["access_token"])"]
    @test serve("GET", "/api/bib"; headers = a3).status == 200
    @test serve("GET", "/api/library/files"; headers = a3).status == 200
    @test serve("GET", "/api/projects"; headers = a3).status == 200
    @test serve("POST", "/api/actions"; headers = a3, body = "{}").status == 403
    @test K.token_caller(kb, t3["access_token"]).permissions == Set(["library", "read", "tasks.view"])
    # A token of the person who runs it for one person is nothing to a shared service.
    t2 = K.oauth_token!(kb, Dict("grant_type" => "authorization_code", "client_id" => client, "redirect_uri" => back,
        "code_verifier" => verifier, "code" => HTTP.queryparams(HTTP.URI(K.issue_code!(kb, K.authorization_request(kb, Dict(P); scopes = K.OWNER_SCOPES), nothing)))["code"]))
    try
        K.SHARED_MODE[] = true
        @test K.token_caller(kb, t2["access_token"]).via == :anonymous
    finally
        K.SHARED_MODE[] = false
    end
    @test K.token_caller(kb, t2["access_token"]).via == :owner
    close(kb)
end

@zset "connecting a folder to one's library" begin
    HTTP = K.HTTP
    kb = open_kb(temp_config(; shared = shared_config(sign_up = :open, default_role = "Learner"), layers = Layer[]))
    K.ensure_roles!(kb)
    sh = kb.config.shared
    ada = K.sign_in!(kb, sh, "Campus", "u1"; email = "ada@x.org", verified = true, name = "Ada")
    K.set_roles!(kb, ada, ["Learner"])
    serve(method, target; headers = Pair{String,String}[], body = "") = K.respond_service(kb, HTTP.Request(method, target, headers, body); shared = true)
    js(r) = K.JSON.parse(String(r.body))
    location(r) = HTTP.header(r, "Location")
    # Signing in for one's library: the scope asks for a token of that permission alone, for the API.
    back = "http://127.0.0.1:4567/callback"
    client = js(serve("POST", "/oauth/register"; body = K.JSON.json(Dict("client_name" => "zemi connect", "redirect_uris" => [back]))))["client_id"]
    verifier = "a-verifier-long-enough-for-pkce-0123456789abcdef"
    P = ["response_type" => "code", "client_id" => client, "redirect_uri" => back, "state" => "s1",
         "code_challenge" => K.pkce_challenge(verifier), "code_challenge_method" => "S256", "scope" => "library"]
    @test "library" in js(serve("GET", "/.well-known/oauth-authorization-server"))["scopes_supported"]
    @test startswith(location(serve("GET", "/oauth/authorize?" * HTTP.escapeuri([P[1:6]; "scope" => "everything"]))), "$back?error=invalid_scope")
    ck = ["Cookie" => "kb_session=$(K.start_session!(kb, ada, sh))"]
    page = String(serve("GET", "/oauth/authorize?" * HTTP.escapeuri(P); headers = ck).body)
    @test occursin("keep your library in step with a folder", page) && occursin("prefers-color-scheme:light", page)
    # A client asking for every scope listed, as claude.ai does, is asking for /mcp.
    every = join(K.OAUTH_SCOPES, " ")
    @test K.offered_scope(every, K.OAUTH_SCOPES) == "mcp"
    @test K.offered_scope("mcp everything", K.OAUTH_SCOPES) === nothing
    @test occursin("act as", String(serve("GET", "/oauth/authorize?" * HTTP.escapeuri([P[1:6]; "scope" => every]); headers = ck).body))
    # What the browser comes back to, approved or not.
    @test occursin("zemi connect is approved", K.approval_page("https://kb.example.org", Dict("code" => "c", "state" => "s")))
    @test occursin("You denied it", K.approval_page("https://kb.example.org", Dict("error" => "access_denied")))
    @test occursin("refused it: invalid_scope", K.approval_page("https://kb.example.org", Dict("error" => "invalid_scope")))
    key = match(r"name=\"form_key\" value=\"([^\"]+)\"", page)[1]
    r = serve("POST", "/oauth/authorize"; headers = [ck; "Content-Type" => "application/x-www-form-urlencoded"],
              body = HTTP.escapeuri([P; ["form_key" => key, "decision" => "allow"]]))
    code = HTTP.queryparams(HTTP.URI(location(r)))["code"]
    t = js(serve("POST", "/oauth/token"; headers = ["Content-Type" => "application/x-www-form-urlencoded"],
                 body = HTTP.escapeuri(["grant_type" => "authorization_code", "code" => code, "client_id" => client, "redirect_uri" => back,
                                        "code_verifier" => verifier])))
    @test t["scope"] == "library"
    caller = K.token_caller(kb, t["access_token"])
    @test caller.user_id == ada && caller.permissions == Set(["library"])
    auth = ["Authorization" => "Bearer $(t["access_token"])"]
    @test serve("GET", "/api/library/files"; headers = auth).status == 200 && serve("GET", "/api/status"; headers = auth).status == 403
    # A refresh keeps the scope.
    t2 = js(serve("POST", "/oauth/token"; headers = ["Content-Type" => "application/x-www-form-urlencoded"],
                  body = HTTP.escapeuri(["grant_type" => "refresh_token", "refresh_token" => t["refresh_token"], "client_id" => client])))
    @test t2["scope"] == "library" && K.token_caller(kb, t2["access_token"]).permissions == Set(["library"])

    # A vault kept in step: sent, read there, and the references Zemi writes come back. (Read here, not by the job a change starts.)
    K.READ_LIBRARIES[] = false
    dir = mktempdir()
    mk(path, text) = (f = joinpath(dir, path); mkpath(dirname(f)); write(f, text); f)
    mk(".obsidian/app.json", "{}")
    mk(".obsidian/workspace.json", "{}")                                   # this machine's own: not sent
    mk(".zemi.toml", "skip = [\"Private\"]\n")
    mk("Private/Diary.md", "Not for the knowledge base.\n")                # never leaves this machine
    tidal = mk("Reading/Tidal mixing.md", "---\narxiv: \"2401.00001\"\n---\n# Tidal mixing\n\nStrongest at spring tide.\n")
    remote = K.InProcessLibrary(kb, caller)
    state = Dict{String,Any}()
    r = K.sync_folder!(remote, dir, "Notes", state)
    paths() = sort([f.path for f in K.library_files(kb, "people/$ada")])
    @test r.up == 3 && paths() == ["Notes/.obsidian/app.json", "Notes/.zemi.toml", "Notes/Reading/Tidal mixing.md"]
    @test sort(collect(keys(K.folder_files(dir; skip = ["Reading"])))) == [".obsidian/app.json", ".zemi.toml"]   # told to skip it
    K.READ_PUT[] = false
    try
        K.read_space!(kb, "people/$ada")
    finally
        K.READ_PUT[] = true
    end
    @test !isnothing(K.source_record(kb, "obsidian", "people/$ada/Notes/Reading/Tidal mixing.md"))
    # What the account page shows of it: the folder, read as a vault, and the sign-in keeping it in step.
    lib = js(serve("GET", "/api/library"; headers = ["Authorization" => "Bearer $(t2["access_token"])"]))
    @test only(lib["folders"])["name"] == "Notes" && only(lib["folders"])["vault"] && only(lib["folders"])["files"] == 3 &&
          only(lib["folders"])["documents"] == 1 && !isempty(only(lib["folders"])["changed"])
    @test only(lib["connections"])["name"] == "zemi connect (connected)" && lib["used"] > 0 && lib["person"]["email"] == "ada@x.org"
    @test only(t for t in js(serve("GET", "/api/me"; headers = ck))["tokens"] if t["scope"] == "library")["revoked"] == false
    r = K.sync_folder!(remote, dir, "Notes", state)
    @test r.down == 1 && occursin("zemi: \"2401.00001\"", read(tidal, String))
    @test K.sync_folder!(remote, dir, "Notes", state) == (; up = 0, down = 0, removed_here = 0, removed_there = 0, waiting = 0, full = false)
    # Changed on both sides, this machine's stands.
    K.put_library_file!(kb, "people/$ada", "Notes/Reading/Tidal mixing.md", Vector{UInt8}("changed there"))
    write(tidal, "changed here")
    @test K.sync_folder!(remote, dir, "Notes", state).up == 1
    @test String(K.read_library_file(kb, "people/$ada", "Notes/Reading/Tidal mixing.md")) == "changed here"
    # Removed on one side, removed on the other.
    note = mk("Topics/Estuaries.md", "Where rivers meet the sea.\n")
    K.sync_folder!(remote, dir, "Notes", state)
    rm(note)
    @test K.sync_folder!(remote, dir, "Notes", state).removed_there == 1 && !("Notes/Topics/Estuaries.md" in paths())
    K.delete_library_file!(kb, "people/$ada", "Notes/Reading/Tidal mixing.md")
    @test K.sync_folder!(remote, dir, "Notes", state).removed_here == 1 && !isfile(tidal)
    K.READ_LIBRARIES[] = true
    close(kb)
end

@zset "zemi connect finds the knowledge base run on this machine" begin
    c = temp_config()
    @test K.site_address("localhost:5173") == "http://localhost:5173" && K.site_address("kb.example.org/") == "https://kb.example.org"
    # Served in development: opened at the development server, its API on another port.
    api_sock = K.Sockets.listen(K.Sockets.localhost, 0)
    api_port = Int(K.Sockets.getsockname(api_sock)[2])
    dev_port = api_port == 65000 ? 65001 : 65000
    r = K.Running(:dev, "http://localhost:$dev_port", "http://127.0.0.1:$api_port", nothing, Any[], Function[], false)
    K.record_served!(c, r)
    try
        @test K.local_api(c) == "http://127.0.0.1:$api_port"
        @test K.connect_site("http://localhost:$dev_port"; c) == "local"          # where it is opened
        @test K.connect_site("127.0.0.1:$api_port"; c) == "local"                 # its API
        @test K.connect_site("local"; c) == "local"
        other = api_port == 64999 ? 64998 : 64999
        @test K.connect_site("http://localhost:$other"; c) == "http://localhost:$other"   # another site on this machine (a tunnel, say)
        @test K.connect_site("kb.example.org"; c) == "https://kb.example.org"
        @test K.site_label("local"; c) == "the knowledge base on this machine, http://localhost:$dev_port"
        @test K.site_label("https://kb.example.org"; c) == "https://kb.example.org"
    finally
        close(api_sock)
    end
    @test K.site_label("local"; c) == "the knowledge base on this machine (not served now)"
    # An address kept from when it was served another way (shared, here) is still this knowledge base.
    @test K.connect_site("http://localhost:$(c.shared.port)"; c) == "local"
    # Nothing answering where it was served: the config's port, as before.
    @test K.local_served(c) === nothing && K.local_api(c) == "http://127.0.0.1:$(K.local_port(c))"
    K.forget_served!(c)
    @test !isfile(K.served_file(c))
end

@zset "zemi connect's app and service" begin
    TK = K.TK
    kb = open_kb(temp_config(; shared = shared_config(sign_up = :open, default_role = "Learner"), layers = Layer[]))
    K.ensure_roles!(kb)
    sh = kb.config.shared
    ada = K.sign_in!(kb, sh, "Campus", "u1"; email = "ada@x.org", verified = true, name = "Ada")
    K.set_roles!(kb, ada, ["Learner"])
    remote = K.InProcessLibrary(kb, K.session_caller(kb, K.start_session!(kb, ada, sh)))
    paths() = sort([f["path"] for f in K.list_files(remote)])
    K.READ_LIBRARIES[] = false
    home = mktempdir()
    try
        withenv("ZEMI_CONFIG" => joinpath(home, "config.toml"), "XDG_DATA_HOME" => joinpath(home, "data")) do
            site = "https://kb.example.org"
            vault, other = mkpath(joinpath(home, "Vault")), mkpath(joinpath(home, "Other"))
            write(joinpath(vault, "Tides.md"), "Spring tides.\n")
            @test K.add_folder!(site, vault; name = "Notes")["name"] == "Notes"
            @test_throws "Another folder is Notes/" K.add_folder!(site, other; name = "Notes")
            # One process syncs a config's folders; it says how they stand, and each file it moves.
            s = K.claim_syncing()
            @test s isa K.Syncer && K.claim_syncing() === nothing && K.syncing_pid() == getpid()
            lines = String[]
            s.line = e -> push!(lines, K.activity_line(e))
            @test K.sync_pass!(s; remote)
            st = K.read_connect_status()
            @test only(st["folders"])["state"] == "in step" && only(st["folders"])["files"] == 1
            @test only(st["activity"])["what"] == "sent" && endswith(only(lines), "Notes  sent  Tides.md")
            # What never leaves this machine, and pausing.
            K.set_skips!("Notes", ["Private/", " "])
            @test K.load_connect_config()["folders"][1]["skip"] == ["Private"]
            mkpath(joinpath(vault, "Private")); write(joinpath(vault, "Private", "Diary.md"), "Not for the group.\n")
            K.sync_pass!(s; remote)
            @test paths() == ["Notes/Tides.md"]
            K.set_paused!(true)
            K.sync_pass!(s; remote)
            @test only(s.status["folders"])["state"] == "paused" && s.status["paused"]
            K.set_paused!(false)
            @test isfile(K.connect_request_path())                                       # a pass is asked for
            K.wait_for_pass(5)
            @test !isfile(K.connect_request_path())                                      # and taken at once

            # The app: what it shows, and adding and removing folders with its keys.
            K.sync_pass!(s; remote)
            m = K.ConnectApp(; syncer = s, remote, next_pass = time() + 1e9)
            K.refresh!(m)
            tb = TK.TestBackend(110, 20)
            draw() = (TK.reset!(tb.buf); TK.view(m, TK.Frame(tb.buf, TK.Rect(1, 1, 110, 20), TK.GraphicsRegion[], TK.PixelSnapshot[])); tb)
            draw()
            @test TK.find_text(tb, "Notes") !== nothing && TK.find_text(tb, "in step") !== nothing && TK.find_text(tb, "Not sent") !== nothing && TK.find_text(tb, "Private") !== nothing
            @test TK.find_text(tb, "sent") !== nothing && TK.find_text(tb, "Tides.md") !== nothing
            # c clears the activity: hidden at once, gone from the status at the syncer's next write, and
            # what moves after shown.
            TK.update!(m, TK.KeyEvent('c'))
            @test isempty(m.status["activity"]) && TK.find_text(draw(), "Nothing moved yet.") !== nothing
            K.write_status(s)
            @test isempty(s.status["activity"]) && isempty(K.read_connect_status()["activity"])
            write(joinpath(vault, "Waves.md"), "Swell.\n")
            K.sync_pass!(s; remote)
            @test [e["path"] for e in K.read_connect_status()["activity"]] == ["Waves.md"]
            K.clear_activity!()
            @test isempty(K.read_connect_status()["activity"])
            rm(joinpath(vault, "Waves.md"))
            K.sync_pass!(s; remote)
            @test paths() == ["Notes/Tides.md"]
            # o opens the library's page: at the site, or where the knowledge base run here is opened.
            @test K.library_page(site) == "$site/service/library" && K.library_page("") === nothing
            @test K.library_page("local") === nothing                                      # not served here
            # Narrow, the table and the activity stay within their panes; the mouse resizes the panes.
            small = TK.TestBackend(50, 16)
            TK.view(m, TK.Frame(small.buf, TK.Rect(1, 1, 50, 16), TK.GraphicsRegion[], TK.PixelSnapshot[]))
            @test all(y -> TK.char_at(small, 50, y) in ('│', '╮', '╯'), 1:16)
            @test TK.find_text(small, "Notes") !== nothing
            border = TK.bottom(m.layout.rects[1])
            TK.update!(m, TK.MouseEvent(5, border, TK.mouse_left, TK.mouse_press, false, false, false))
            TK.update!(m, TK.MouseEvent(5, border + 2, TK.mouse_left, TK.mouse_drag, false, false, false))
            TK.update!(m, TK.MouseEvent(5, border + 2, TK.mouse_left, TK.mouse_release, false, false, false))
            draw()
            @test TK.bottom(m.layout.rects[1]) != border
            # Choosing what syncs: the folder as a tree, each file and folder marked; space switches one, Enter saves.
            m.table.selected = 1
            TK.update!(m, TK.KeyEvent('e'))
            @test m.dialog == :choose && TK.find_text(draw(), "What syncs") !== nothing
            ch = m.chooser
            @test [n.label for n in ch.tree.root.children] == ["[ ] Private", "[✓] Tides.md"] && startswith(ch.tree.root.label, "[-] ")
            TK.update!(m, TK.KeyEvent(:down))                                                # Private
            TK.update!(m, TK.KeyEvent(' '))
            TK.update!(m, TK.KeyEvent(:down))                                                # Tides.md
            TK.update!(m, TK.KeyEvent(' '))
            @test [n.label for n in ch.tree.root.children] == ["[✓] Private", "[ ] Tides.md"]
            TK.update!(m, TK.KeyEvent(:enter))
            @test m.dialog == :none && K.load_connect_config()["folders"][1]["skip"] == ["Tides.md"]
            K.set_skips!("Notes", ["Private"])
            TK.update!(m, TK.KeyEvent('a'))
            @test m.dialog == :add_path && TK.find_text(draw(), "Add a folder") !== nothing
            TK.set_text!(m.input, joinpath(home, "Oth"))
            TK.update!(m, TK.KeyEvent(:tab))
            @test TK.text(m.input) == other * "/"                                         # Tab completes the path
            TK.update!(m, TK.KeyEvent(:enter))
            @test m.dialog == :add_name && TK.text(m.input) == "Other"
            TK.update!(m, TK.KeyEvent(:enter))
            @test m.dialog == :none && [f["name"] for f in K.load_connect_config()["folders"]] == ["Notes", "Other"]
            K.refresh!(m)
            m.table.selected = 1
            TK.update!(m, TK.KeyEvent('d'))
            @test m.dialog == :remove && TK.find_text(draw(), "also remove its files from your library") !== nothing
            TK.update!(m, TK.KeyEvent('r'))
            K.refresh!(m)
            @test first(K.app_folders(m))["state"] == "removing"
            K.sync_pass!(s; remote)                                                         # whoever syncs removes them
            @test isempty(paths()) && [f["name"] for f in K.load_connect_config()["folders"]] == ["Other"]
            @test isfile(joinpath(vault, "Tides.md"))                                      # the folder here is left
            TK.update!(m, TK.KeyEvent(:escape))
            @test m.quit
            K.release!(s)
            @test K.syncing_pid() === nothing && K.read_connect_status()["pid"] == 0
            again = K.claim_syncing()
            @test again isa K.Syncer
            K.release!(again)
        end
    finally
        K.READ_LIBRARIES[] = true
        close(kb)
    end
end


@zset "the knowledge base run here syncs zemi connect's folders" begin
    kb = open_kb(temp_config(; layers = Layer[]))
    K.READ_LIBRARIES[] = false
    home = mktempdir()
    # What `zemi connect` tells the running knowledge base, as it would be answered there: a change,
    # from this machine.
    follow() = K.respond_local(kb, K.HTTP.Request("POST", "/api/connect/follow", K.local_change_headers(kb.config)))
    @test K.respond_local(kb, K.HTTP.Request("POST", "/api/connect/follow")).status == 403              # not without them
    try
        withenv("ZEMI_CONFIG" => joinpath(home, "config.toml"), "XDG_DATA_HOME" => joinpath(home, "data")) do
            vault = mkpath(joinpath(home, "Vault"))
            write(joinpath(vault, "Tides.md"), "Spring tides.\n")
            K.add_folder!("local", vault; name = "Notes")
            here() = [f.path for f in K.library_files(kb, "people/local")]
            K.STOPPING[] = false
            @test K.follow_connect!(kb) === nothing && !K.synced_by_local()                   # not asked to
            @test K.JSON.parse(String(follow().body))["syncing"] == false
            # Asked to, it syncs them into the library of whoever runs it, in this process, and says it does.
            @test !K.set_background!(true)                                                   # no knowledge base served here to tell
            @test K.synced_by_local() && K.load_connect_config()["background"] === true
            @test K.JSON.parse(String(follow().body))["syncing"] == true
            t = K.CONNECT_FOLLOWER[]
            @test K.follow_connect!(kb) === t                                                # one at a time
            @test timedwait(() -> here() == ["Notes/Tides.md"], 20) == :ok
            st = K.read_connect_status()
            @test st["by"] == K.LOCAL_SYNCER && st["pid"] == getpid() && only(st["folders"])["state"] in ("in step", "syncing")
            # The library's page says so.
            machine() = K.library_overview(kb, K.local_caller(kb))["this_machine"]
            @test machine()["by"] == K.LOCAL_SYNCER && only(machine()["folders"])["name"] == "Notes" && !machine()["paused"]
            # A pass asked for is made at once.
            write(joinpath(vault, "Currents.md"), "Rip currents.\n")
            K.request_pass()
            @test timedwait(() -> sort(here()) == ["Notes/Currents.md", "Notes/Tides.md"], 20) == :ok
            # Stopped, it lets go of the syncing and ends, which the app or a pass can take up.
            @test K.connect_cli(["--stop"]) == 0 && !K.synced_by_local()
            @test K.JSON.parse(String(follow().body))["syncing"] == false && istaskdone(t)
            @test K.syncing_pid() === nothing && K.read_connect_status()["by"] == "" && machine()["by"] == ""
            # Turned on from the command line, and taken up when the knowledge base is told.
            @test K.connect_cli(["--background"]) == 0 && K.follow_connect!(kb) isa Task
            K.set_background!(false); follow()
            # Folders kept with a knowledge base elsewhere are not its to sync.
            c = K.load_connect_config(); c["site"] = "https://kb.example.org"; K.save_connect_config!(c)
            @test_throws "not the knowledge base run here" K.set_background!(true)
            @test machine() === nothing
            # Only the person running it can tell it.
            @test K.handle(kb, K.HTTP.Request("POST", "/api/connect/follow"), K.ANONYMOUS).status in (401, 403)
        end
    finally
        K.STOPPING[] = true
        t = K.CONNECT_FOLLOWER[]
        t === nothing || wait(t)
        K.STOPPING[] = false
        K.READ_LIBRARIES[] = true
        close(kb)
    end
end
@zset "linking Zotero groups from the site" begin
    HTTP, JSON = K.HTTP, K.JSON
    # A stand-in Zotero: group 7 public, group 8 private (read with its key alone); each holds one data set.
    item(key, title) = Dict("key" => key, "version" => 1,
                            "data" => Dict("key" => key, "itemType" => "dataset", "title" => title, "creators" => [], "date" => "2026"))
    held = Dict("7" => [item("A1", "Reef temperature logs")], "8" => [item("B1", "Private survey grids")])
    names = Dict("7" => "Reef papers", "8" => "Survey team")
    port = 18000 + rand(0:999)
    server = HTTP.serve!("127.0.0.1", port) do req
        m = match(r"^/groups/(\d+)(/.*)?$", HTTP.URI(req.target).path)
        m === nothing || !haskey(held, m[1]) && return HTTP.Response(404, "")
        m[1] == "8" && HTTP.header(req, "Zotero-API-Key", "") != "k-secret" && return HTTP.Response(403, "")
        m[2] === nothing && return HTTP.Response(200, JSON.json(Dict("data" => Dict("name" => names[m[1]]))))
        HTTP.Response(200, ["Last-Modified-Version" => "1", "Total-Results" => string(length(held[m[1]]))], JSON.json(held[m[1]]))
    end
    saved = (K.ZOTERO_API[], K.ZOTERO_PRESCREEN[])
    K.ZOTERO_API[] = "http://127.0.0.1:$port"
    K.ZOTERO_PRESCREEN[] = (kb, items, notes) -> Dict(String(it["key"]) => (; as = "resource", type = "dataset", sure = true, why = "a data set")
                                                      for it in items)
    home = mktempdir()
    sh = shared_config(sign_up = :open, default_role = "Learner")
    kb = open_kb(temp_config(shared = sh, layers = Layer[]))
    K.ensure_roles!(kb)
    account(email, roles) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, roles); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    ada, bea, cy = account("ada@x.org", ["Learner"]), account("bea@x.org", ["Learner"]), account("cy@x.org", ["Admin"])
    settled() = timedwait(() -> !K.source_running("zotero"), 60)
    titles() = sort([String(r.title) for r in K.query(kb, "SELECT title FROM papers WHERE kind = 'resource'")])
    try
        withenv("ZEMI_CONFIG" => joinpath(home, "config.toml")) do
            K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
            K.create_project!(kb, "Surveys"; key = "SV", owner = ada, by = K.person("Ada"))
            K.set_member!(kb, "RF", bea, "contributor"; by = "ada@x.org")
            @test !K.used_here(kb, K.registered_source("zotero"))                   # nothing linked, nothing configured
            # A contributor may not link a group; the project's maintainer may, by its address.
            @test_throws "manage the project" K.link_zotero!(kb, as(bea), "RF", "7")
            r = K.link_zotero!(kb, as(ada), "RF", "https://www.zotero.org/groups/7/reef-papers")
            @test r == (; group = "7", name = "Reef papers", items = 1)
            settled()
            @test K.used_here(kb, K.registered_source("zotero")) && titles() == ["Reef temperature logs"]
            @test only(x.target for x in K.library(kb, "RF")) |> id -> K.paper_row(kb, id).title == "Reef temperature logs"
            g = only(K.zotero_links_json(kb, "RF"))
            @test g["name"] == "Reef papers" && g["items"] == 1 && isempty(g["error"]) && !g["private"] && g["linked_by"] == "ada@x.org"
            # A group is linked to one project; a private one needs a key Zotero accepts, kept where the service alone reads it.
            @test_throws "linked to RF already" K.link_zotero!(kb, as(cy), "SV", "7")
            @test_throws "is private" K.link_zotero!(kb, as(cy), "SV", "8")
            @test_throws "refused that key" K.link_zotero!(kb, as(cy), "SV", "8"; key = "wrong")
            @test_throws "Zotero has no group 9" K.link_zotero!(kb, as(cy), "SV", "9")
            @test_throws "Give a Zotero group's address" K.link_zotero!(kb, as(cy), "SV", "reefs")
            @test K.link_zotero!(kb, as(cy), "SV", "8"; key = "k-secret").name == "Survey team"          # an admin, for any project
            file = joinpath(home, "zotero-keys", "8.key")
            @test strip(read(file, String)) == "k-secret" && filemode(file) & 0o777 == 0o600
            settled()
            @test titles() == ["Private survey grids", "Reef temperature logs"]
            @test only(K.zotero_links_json(kb, "SV"))["private"] && !occursin("k-secret", JSON.json(K.zotero_links_json(kb)))
            # A key revoked: that group's reading fails and says so, the other's goes on.
            write(file, "revoked\n")
            push!(held["7"], item("A2", "Reef light loggers"))
            held["7"][1]["version"] = 2; held["7"][2]["version"] = 2
            K.zotero_poll(K.SourceRun(kb, K.registered_source("zotero")))
            @test occursin("refused", only(K.zotero_links_json(kb, "SV"))["error"]) && "Reef light loggers" in titles()
            # Unlinked: its key goes and it is no longer read; what it brought in stays.
            @test_throws "manage the project" K.unlink_zotero!(kb, as(bea), "RF", "7")
            K.unlink_zotero!(kb, as(cy), "SV", "8")
            @test !isfile(file) && isempty(K.zotero_links_json(kb, "SV")) && "Private survey grids" in titles()
            # Through the API: the project's groups, and whether the caller may link one.
            serve(uid, method, target; body = "") =
                K.respond_service(kb, HTTP.Request(method, target, ["Cookie" => "kb_session=$(K.start_session!(kb, uid, sh))", "X-Zemi" => "1"], body);
                                  shared = true)
            listed = JSON.parse(String(serve(bea, "GET", "/api/projects/RF/zotero").body))
            @test only(listed["groups"])["group"] == "7" && listed["may_link"] == false
            @test JSON.parse(String(serve(ada, "GET", "/api/projects/RF/zotero").body))["may_link"] == true
            # The Configuration page: every group read, and whether items are sorted first.
            all_groups = JSON.parse(String(serve(cy, "GET", "/api/zotero").body))
            @test only(all_groups["groups"])["project"] == "RF" && all_groups["prescreen"] == true
            @test serve(bea, "GET", "/api/zotero").status == 403
            @test serve(ada, "POST", "/api/projects/RF/zotero/7/unlink").status == 200 && isempty(K.zotero_links_json(kb))
        end
    finally
        K.ZOTERO_API[], K.ZOTERO_PRESCREEN[] = saved
        close(server)
        close(kb)
    end
end

@zset "renaming a person renames what they wrote" begin
    sh = shared_config(sign_up = :open, default_role = "Learner")
    kb = open_kb(temp_config(shared = sh, layers = Layer[]))
    K.ensure_roles!(kb)
    ada = K.sign_in!(kb, sh, "Campus", "ada@x.org"; email = "ada@x.org", name = "alovelace", verified = true)
    K.set_roles!(kb, ada, ["Learner"])
    me, bot = K.person("alovelace"; id = "ada@x.org"), K.agent("Claude for alovelace"; id = "ada@x.org")
    try
        K.create_project!(kb, "Tides"; key = "TD", owner = ada, by = me)
        t = K.create_task!(kb, "TD", "Gauge the tides"; by = me)
        note = K.note_task!(kb, t, "Starting with the north gauge."; by = me)
        K.note_task!(kb, t, "Which gauge first?"; kind = "question", to = "anyone", by = me)
        K.note_task!(kb, t, "Read the north gauge."; kind = "progress", by = bot)
        f = K.create_finding!(kb, "TD", "Spring tides run higher"; by = me)
        K.update_finding!(kb, f; status = "accepted", by = me)
        c = K.comment_finding!(kb, f, "Checked against last year."; by = me)
        K.set_name!(kb, ada, "Ada Lovelace")
        # Everything she wrote goes by her name now, and what an agent did for her too.
        task = K.task(kb, t)
        @test task.created_by == "Ada Lovelace"
        @test [e.who for e in task.activity if e.kind in ("comment", "question", "progress")] == ["Ada Lovelace", "Ada Lovelace", "Claude for Ada Lovelace"]
        @test only(K.waiting_questions(kb; project = "TD")).asker == "Ada Lovelace"
        @test all(e.who == "Ada Lovelace" for e in K.people_events(kb, "TD", 0))
        fd = K.finding(kb, f)
        @test fd.created_by == "Ada Lovelace" && fd.status_by == "Ada Lovelace"
        @test all(a.who == "Ada Lovelace" for a in K.finding_activity(kb, f))
        @test only(K.finding_versions(kb, f)).changed_by == "Ada Lovelace"
        # A mention of her in plain text (a notification) is written with her name as it is now.
        @test K.readable_at_references(kb, "@[alovelace](person:ada@x.org) checks @[the gauge task](task:td-1), `@[x](person:ada@x.org)`") ==
              "@Ada Lovelace checks @TD-1, `@[x](person:ada@x.org)`"
        # Her notes and comments are still hers to edit, under her new name.
        renamed = K.person("Ada Lovelace"; id = "ada@x.org")
        @test K.edit_note!(kb, t, note, "Starting with the south gauge."; by = renamed) == note
        @test K.edit_finding_comment!(kb, f, c, "Checked against two years."; by = renamed) === nothing
        @test_throws "edits only its own" K.edit_note!(kb, t, note, "Not mine."; by = K.agent("Claude for Ada Lovelace"; id = "ada@x.org"))
    finally
        close(kb)
    end
end

@zset "sharing and contributing what one holds" begin
    sh = shared_config(sign_up = :open, default_role = "Learner")
    kb = open_kb(temp_config(shared = sh, layers = Layer[]))
    K.ensure_roles!(kb)
    account(email, roles) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, roles); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    ada, bea, cy = account("ada@x.org", ["Learner"]), account("bea@x.org", ["Learner"]), account("cy@x.org", ["Learner"])
    K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
    K.set_member!(kb, "RF", bea, "contributor"; by = "ada@x.org")
    access(id) = K.scalar(kb, "SELECT access FROM papers WHERE doc_id = ?", (id,))
    sees(uid, id) = K.document_visible(kb, as(uid), id)
    try
        # A note of Ada's, private to her.
        note, _ = K.put_record!(kb, "obsidian", (; key = "people/$ada/Notes/Survey.md", title = "Reef survey", date = "2026-11-01",
                                               sections = ["Seen" => "Bleaching on the north side."]); read = false, holder = ada)
        @test sees(ada, note) && !sees(bea, note) && !sees(cy, note)
        # Shared with a project its members see it; it stays hers, and private again it is hers alone.
        @test_throws "No document" K.share_document!(kb, as(bea), note, "open")              # not Bea's to share
        @test_throws "No project" K.share_document!(kb, as(ada), note, "projects"; projects = ["XX"])
        @test K.share_document!(kb, as(ada), note, "projects"; projects = ["RF"]) == "projects"
        @test sees(bea, note) && !sees(cy, note) && K.document_holders(kb, note) == [ada]
        K.share_document!(kb, as(ada), note, "open")
        @test sees(cy, note) && !(note in K.closed_documents(kb))
        K.share_document!(kb, as(ada), note, "private")
        @test !sees(bea, note) && !sees(cy, note)
        # A paper of Ada's shared with a project: the site is built without it, and its page is answered to them.
        paper = only(K.add_papers!(kb, ["2609.00002"]; holder = ada))
        K.share_document!(kb, as(ada), paper, "projects"; projects = ["RF"])
        @test sees(bea, paper) && !sees(cy, paper) && isempty(K.query(kb, "SELECT 1 FROM papers WHERE doc_id = ? AND $(K.literature_sql())", (paper,)))
        @test K.closed_paper_response(kb, as(cy), "/kb-data/papers/2609-00002.json").status == 404
        @test K.closed_paper_response(kb, as(bea), "/kb-data/papers/2609-00002.json").status == 200
        # Contributed, a paper is the group's: held for no one.
        @test K.contribute_document!(kb, as(ada), paper) == paper
        @test access(paper) == "open" && isempty(K.document_holders(kb, paper)) && sees(cy, paper)
        # Contributed, a note is copied into a record the group owns; while hers is as contributed, what she finds shows the copy.
        c = K.contribute_document!(kb, as(ada), note; access = "projects", projects = ["RF"])
        @test c != note && K.record_row(kb, c).source == "contributions" && occursin("Contributed by", K.record_row(kb, c).label)
        @test sees(bea, c) && !sees(cy, c) && !sees(bea, note) && isempty(K.document_holders(kb, c))
        @test K.superseded_documents(kb, as(ada)) == Set([note]) && note in K.unfound_documents(kb, as(ada))
        # Her library lists what she holds, and who sees each.
        mine = K.list_documents(kb; state = "mine", held = K.held_documents(kb, ada), except = K.others_private(kb, as(ada))).documents
        @test [(d.id, d.access, d.held) for d in mine] == [(note, "private", true)]
        # Changed since, hers is found again; contributed again, the group's is brought up to date, its id kept.
        K.put_record!(kb, "obsidian", (; key = "people/$ada/Notes/Survey.md", title = "Reef survey", date = "2026-11-01",
                                       sections = ["Seen" => "Bleaching on both sides."]); read = false, holder = ada)
        @test isempty(K.superseded_documents(kb, as(ada)))
        @test K.contribute_document!(kb, as(ada), note) == c && access(c) == "open" && sees(cy, c)
        @test occursin("both sides", join((s["text"] for s in K.record_document(kb, c)["sections"]), " "))
        # Taking one out of one's library: it goes when no one else holds it; a vault's note is deleted in the vault.
        mine = only(K.add_papers!(kb, ["2609.00005"]; holder = ada))
        K.add_papers!(kb, [mine]; holder = bea)
        @test occursin("others still have it", K.remove_held!(kb, as(ada), mine)) && K.document_holders(kb, mine) == [bea]
        @test_throws "No document" K.remove_held!(kb, as(ada), mine)
        @test occursin("is gone", K.remove_held!(kb, as(bea), mine)) && ismissing(K.paper_id(kb, mine))
        @test_throws "a note in your vault" K.remove_held!(kb, as(ada), note)
        # Leaving: what is hers alone goes, shared or not; what she contributed, and what others hold too, stays.
        shared = only(K.add_papers!(kb, ["2609.00003"]; holder = ada))
        K.share_document!(kb, as(ada), shared, "open")
        both = only(K.add_papers!(kb, ["2609.00004"]; holder = ada))
        K.add_papers!(kb, [both]; holder = bea)
        K.put_library_file!(kb, "people/$ada", "Notes/Survey.md", Vector{UInt8}("x"))
        r = K.remove_library!(kb, ada)
        @test r.files == 1 && isempty(K.library_files(kb, "people/$ada"))
        @test ismissing(K.paper_id(kb, note)) && ismissing(K.paper_id(kb, shared))
        @test !ismissing(K.paper_id(kb, c)) && !ismissing(K.paper_id(kb, paper)) && K.document_holders(kb, both) == [bea]
        # The group taking up a paper someone holds makes it the group's.
        K.add_papers!(kb, [both])
        @test access(both) == "open" && isempty(K.document_holders(kb, both))
    finally
        close(kb)
    end
end

@zset "a vault from one's machine to the group" begin
    sh = shared_config(sign_up = :open, default_role = "Learner")
    kb = open_kb(temp_config(shared = sh, layers = Layer[]))
    K.ensure_roles!(kb)
    account(email) = K.sign_in!(kb, sh, "Campus", email; email, verified = true)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    ada, bea = account("ada@x.org"), account("bea@x.org")
    K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
    K.set_member!(kb, "RF", bea, "contributor"; by = "ada@x.org")
    found(uid, q) = [h.doc_id for h in K.search(kb, q; limit = 20, keyword = true, layers = String[], except = K.unfound_documents(kb, as(uid)))]
    dir = mktempdir()
    mk(path, text) = (f = joinpath(dir, path); mkpath(dirname(f)); write(f, text); f)
    mk(".obsidian/app.json", "{}")
    mk("Survey.md", "# Reef survey\n\nBleaching on the north side of the atoll.\n")
    K.READ_LIBRARIES[] = false
    K.READ_PUT[] = false                                                    # read here, as each comes
    try
        # Ada's vault, synced from her machine and read: hers alone.
        K.sync_folder!(K.InProcessLibrary(kb, as(ada)), dir, "Notes", Dict{String,Any}())
        K.read_space!(kb, "people/$ada")
        note = K.source_record(kb, "obsidian", "people/$ada/Notes/Survey.md")
        K.read_record!(kb, note)
        @test note !== nothing && K.document_visible(kb, as(ada), note) && !K.document_visible(kb, as(bea), note)
        @test note in found(ada, "bleaching atoll") && !(note in found(bea, "bleaching atoll"))
        # Shared with the project: Bea finds it.
        K.share_document!(kb, as(ada), note, "projects"; projects = ["RF"])
        @test note in found(bea, "bleaching atoll")
        # Contributed: the group's copy, found by both, and by Ada in her note's place.
        c = K.contribute_document!(kb, as(ada), note; access = "projects", projects = ["RF"])
        K.read_record!(kb, c)
        @test c in found(bea, "bleaching atoll") && c in found(ada, "bleaching atoll") && !(note in found(ada, "bleaching atoll"))
        # Ada leaves: her note goes, the group keeps what she contributed.
        K.remove_library!(kb, ada)
        @test ismissing(K.paper_id(kb, note)) && c in found(bea, "bleaching atoll")
    finally
        K.READ_LIBRARIES[] = true
        K.READ_PUT[] = true
        close(kb)
    end
end

@zset "status identifies the instance" begin
    c = temp_config(; shared = shared_config(base_url = "https://reef.example.org"), group = K.Group(; name = "Reef lab"))
    kb = open_kb(c)
    shared = K.SHARED_MODE[]
    try
        K.SHARED_MODE[] = true
        status = K.format_status(kb)
        @test occursin("Reef lab (Zemi $(pkgversion(K)))", status)
        @test occursin("https://reef.example.org", status)
        @test !occursin(K.db_path(c), status)
        K.SHARED_MODE[] = false
        @test occursin(K.db_path(c), K.format_status(kb))
    finally
        K.SHARED_MODE[] = shared
        close(kb)
    end
end

@zset "public about page" begin
    folder = mktempdir()
    path = joinpath(folder, "config.toml")
    write(path, "data_dir = 'data'\n")
    kb = open_kb(K.load_config(path))
    get_page(path) = K.respond_service(kb, K.HTTP.Request("GET", path); shared = true)
    try
        r = get_page("/about")
        html = String(r.body)
        @test r.status == 200 && startswith(K.HTTP.header(r, "Content-Type"), "text/html")
        @test occursin(string(pkgversion(K)), html) && occursin("https://github.com/kahliburke/Zemi.jl", html) && occursin("Kahli Burke", html)
        @test [m.captures[1] for m in eachmatch(r"<h2>(.*?)</h2>", html)] == ["Software"]
        @test !occursin("id=\"models\"", html)
        @test !occursin("/about#models", String(get_page("/privacy").body))
        login = String(get_page("/auth/sign-in").body)
        @test all(link -> occursin("href=\"/$link\"", login), ["privacy", "about"])
        @test get_page("/projects").status == 302
        @test K.respond_service(kb, K.HTTP.Request("POST", "/about"); shared = true).status == 405

        # All instance names and disclosures in this fixture are fictional.
        conf = Dict{String,Any}(
            "data_dir" => "data", "contact" => "fallback@example.invalid",
            "summarizer" => "example-writer", "code_summarizer" => "example-writer", "judge" => "example-writer",
            "tutor" => "example-agent", "notebooker" => "example-writer", "analyst" => "example-writer",
            "summarizers" => [Dict("name" => "example-writer", "model" => "example-writer-v1", "url" => K.OPENAI_URL),
                              Dict("name" => "example-agent", "kind" => "agent", "model" => "acp:opencode:example/tutor"),
                              Dict("name" => "unused", "model" => "unused-model", "url" => K.ZEN_URL)],
            "layers" => [Dict("name" => "vectors", "unit" => "paper", "model" => "example-embed"),
                         Dict("name" => "vectors2", "unit" => "section", "model" => "example-embed"),
                         Dict("name" => "custom", "unit" => "chunk", "model" => "example-custom",
                              "url" => "https://secret-host.example.invalid/private", "key" => "env:SECRET_SETTING")],
            "about" => Dict{String,Any}("operator" => "Example <Lab>", "hosting_provider" => "Example & Co.",
                        "data_region" => "Example region", "domain_holder" => "Example holder",
                        "funding" => "Domain → Example sponsor\nHosting → Example lab", "models" => ["Example & Model"],
                        "note" => "<script>fictional</script>"))
        function reload()
            open(io -> K.TOML.print(io, conf), path, "w")
            kb.config = K.load_config(path)
        end
        reload()
        html = String(get_page("/about").body)
        @test all(occursin(s, html) for s in ("fallback@example.invalid", "Example &lt;Lab&gt;", "Example &amp; Co.",
                    "Example region", "Example holder", "Domain → Example sponsor", "Hosting → Example lab",
                    "Example &amp; Model", "&lt;script&gt;fictional&lt;/script&gt;"))
        @test all(occursin(s, html) for s in ("example-writer-v1 (OpenAI)", "example/tutor (OpenCode)", "example-custom"))
        @test count("example-embed (Ollama)", html) == 1
        @test !any(occursin(s, html) for s in ("secret-host", "SECRET_SETTING", "unused-model", "<script>fictional"))
        @test occursin("href=\"/about#models\"", String(get_page("/privacy").body))
        conf["about"]["contact"] = "about@example.invalid"
        conf["about"]["infer_models"] = false
        reload()
        html = String(get_page("/about").body)
        @test occursin("about@example.invalid", html) && !occursin("fallback@example.invalid", html)
        @test occursin("Example &amp; Model", html) && !occursin("example-writer-v1", html)
        conf["about"]["models"] = ["  "]
        reload()
        @test !occursin("/about#models", String(get_page("/privacy").body))
    finally
        close(kb)
    end
end

@zset "writing a document together" begin
    sh = shared_config(sign_up = :open, default_role = "Reader")
    kb = open_kb(temp_config(shared = sh, layers = Layer[], slate = K.SlateConfig(shared = true)))
    K.ensure_roles!(kb)
    account(email) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, ["Learner"]); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    ada, bea, cy = account("ada@x.org"), account("bea@x.org"), account("cy@x.org")
    K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
    K.create_project!(kb, "Other"; key = "OT", owner = cy, by = K.person("Cy"))
    K.set_member!(kb, "RF", bea, "contributor")
    ticket(uid, doc = "doc-1") = K.collab_ticket!(kb, as(uid), "rf", doc)
    t = ticket(ada)
    @test t.room == "RF/doc-1" && t.path == "/api/collab" && length(t.ticket) == 48 && isempty(t.rooms)
    @test_throws "No project RF" ticket(cy)
    @test_throws "A document's id" ticket(ada, "../x")
    r = K.handle(kb, K.HTTP.Request("POST", "/api/projects/RF/collab/ticket", [], K.JSON.json(Dict("document" => "doc-2"))), as(bea))
    @test r.status == 200 && K.JSON.parse(String(r.body))["room"] == "RF/doc-2"

    # Hubs' keys: registered for the person signed in, vouched for while they may contribute.
    ka, kb2, kc = "rq:rM>}U?@Lns47E1%kR.o@n%FcmmsL/@{H8]yf7", "Yne@\$w-vo<fVvi]a<NY6T1ed:M\$fCG*[IaLV{hID", "b9d4f4X0f.qz2nV1d8F]rjDuh{1:6PG(w3e@5k@^"
    @test_throws "Z85" K.register_hub_key!(kb, as(ada), "short")
    @test K.register_hub_key!(kb, as(ada), ka; label = "Ada's laptop").label == "Ada's laptop"
    @test K.register_hub_key!(kb, as(ada), ka).label == "Ada's laptop"                 # seen again, label kept
    @test_throws "someone else's" K.register_hub_key!(kb, as(bea), ka)
    hub(uid, key) = K.handle(kb, K.HTTP.Request("POST", "/api/projects/RF/collab/ticket", [],
                                                K.JSON.json(Dict("document" => "doc-3", "hub_key" => key))), as(uid))
    r = hub(bea, kb2)                                                                     # a ticket registers the hub
    keys = K.JSON.parse(String(r.body))["hub_keys"]
    @test r.status == 200 && Set(k["key"] for k in keys) == Set([ka, kb2])
    K.register_hub_key!(kb, as(cy), kc)                                                   # Cy reaches no RF: not in its rooms
    @test Set(k.key for k in K.room_hub_keys(kb, "RF")) == Set([ka, kb2]) && [k.key for k in K.room_hub_keys(kb, "OT")] == [kc]
    @test K.revoke_hub_key!(kb, as(bea), kb2) && !K.revoke_hub_key!(kb, as(ada), kc)
    @test [k.key for k in K.room_hub_keys(kb, "RF")] == [ka]
    @test_throws "revoked" K.register_hub_key!(kb, as(bea), kb2)
    K.register_hub_key!(kb, as(bea), "8nOS4bP.9tV:5Xx1M]R]^l)w+=Uj%2&\$K}f0.T1o")

    server = K.HTTP.listen!(K.service_handler(kb, req -> K.HTTP.Response(200, "plain")), "127.0.0.1", 0)
    port = K.HTTP.port(server)
    url(tk) = "ws://127.0.0.1:$port/api/collab?ticket=$tk"
    # A browser of the room: its socket and what it receives.
    function peer(tk)
        inbox, ready = Channel{Any}(100), Channel{Any}(1)
        task = @async K.HTTP.WebSockets.open(url(tk)) do ws
            put!(ready, ws)
            for m in ws
                put!(inbox, K.JSON.parse(String(m)))
            end
        end
        bind(ready, task)
        return take!(ready), inbox
    end
    say(ws, d) = K.HTTP.WebSockets.send(ws, K.JSON.json(d))
    next(inbox) = timedwait(() -> isready(inbox), 5.0) == :ok ? take!(inbox) : nothing
    try
        @test String(K.HTTP.get("http://127.0.0.1:$port/").body) == "plain"
        @test_throws Exception peer("nonsense")
        a, a_in = peer(t.ticket)
        b, b_in = peer(ticket(bea).ticket)
        for ws in (a, b)
            say(ws, Dict("type" => "subscribe", "topics" => ["RF/doc-1", "RF/doc-1#relay", "OT/x", "RF/doc-10"]))
        end
        say(a, Dict("type" => "ping"))
        @test next(a_in) == Dict("type" => "pong")
        say(a, Dict("type" => "publish", "topic" => "RF/doc-1", "data" => Dict("type" => "announce", "from" => "a")))
        got = next(b_in)
        @test got["data"]["from"] == "a" && got["clients"] == 2
        say(b, Dict("type" => "publish", "topic" => "RF/doc-1#relay", "data" => "update"))
        @test next(a_in)["data"] == "update"
        # Only the ticket's room: another project's topic, or another document's, is not joined.
        say(a, Dict("type" => "publish", "topic" => "OT/x", "data" => "stray"))
        say(a, Dict("type" => "publish", "topic" => "RF/doc-10", "data" => "stray"))
        say(a, Dict("type" => "ping"))
        @test next(a_in) == Dict("type" => "pong") && !isready(b_in) && !isready(a_in)
        rooms = K.collab_rooms("RF")
        @test only(rooms).document == "doc-1" && [p.name for p in only(rooms).people] == [K.caller_name(as(ada)), K.caller_name(as(bea))]
        @test isempty(K.collab_rooms("OT"))
        # Taken off the project, a ticket of theirs no longer admits them.
        kept = ticket(bea).ticket
        @test K.collab_admit(kb, kept) !== nothing
        K.set_member!(kb, "RF", bea, "")
        @test K.collab_admit(kb, kept) === nothing
        @test_throws Exception peer(kept)
        @test [k.key for k in K.room_hub_keys(kb, "RF")] == [ka]                     # nor do her hubs' keys count there
        close(a); close(b)
        @test timedwait(() -> isempty(K.collab_rooms("RF")), 5.0) == :ok
    finally
        close(server)
        close(kb)
    end
end

# A room's socket is checked when it opens and stays open, so losing access to the project ends it:
# taken off the project, a role that no longer reaches it, the account disabled, the token revoked.
# The others in the room stay.
@zset "losing access to a project ends a person's sockets in its rooms" begin
    sh = shared_config(sign_up = :open, default_role = "Reader")
    kb = open_kb(temp_config(shared = sh, layers = Layer[], slate = K.SlateConfig(shared = true)))
    K.ensure_roles!(kb)
    account(email) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, ["Learner"]); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    ada, bea, cy, dee, eve = account("ada@x.org"), account("bea@x.org"), account("cy@x.org"), account("dee@x.org"), account("eve@x.org")
    K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
    foreach(uid -> K.set_member!(kb, "RF", uid, "contributor"), (bea, cy, dee, eve))
    eve_token = K.create_token!(kb, eve; name = "Eve's hub", permissions = ["tasks.view", "tasks.edit"])
    ticket(caller) = K.collab_ticket!(kb, caller, "rf", "doc-1").ticket
    server = K.HTTP.listen!(K.service_handler(kb, req -> K.HTTP.Response(200, "plain")), "127.0.0.1", 0)
    url(tk) = "ws://127.0.0.1:$(K.HTTP.port(server))/api/collab?ticket=$tk"
    # A browser in the room, announcing itself as page `id`: its socket, how the socket ended
    # (`(code, reason)`), and what it received.
    function peer(tk, id)
        ready, ended, inbox = Channel{Any}(1), Channel{Any}(1), Channel{Any}(100)
        @async try
            K.HTTP.WebSockets.open(url(tk)) do ws
                put!(ready, ws)
                for m in ws; put!(inbox, K.JSON.parse(String(m))); end
                # The loop can end quietly when the socket closes before it reads the close frame;
                # the frame is kept on the socket.
                cb = ws.closebody
                put!(ended, cb === nothing ? (1000, "") : (cb.code, cb.reason))
            end
        catch e
            isready(ready) || put!(ready, e)
            put!(ended, e isa K.HTTP.WebSockets.WebSocketError ? (e.message.code, e.message.reason) : e)
        end
        ws = take!(ready)
        K.HTTP.WebSockets.send(ws, K.JSON.json(Dict("type" => "subscribe", "topics" => ["RF/doc-1"])))
        K.HTTP.WebSockets.send(ws, K.JSON.json(Dict("type" => "publish", "topic" => "RF/doc-1", "data" => Dict("type" => "announce", "from" => id))))
        return ws, ended, inbox
    end
    # What the knowledge base itself sent a page (not the others' `publish`).
    told(inbox) = [m for m in (isready(inbox) ? [take!(inbox) for _ in 1:Base.n_avail(inbox)] : []) if m["type"] != "publish"]
    ended_by(ch) = timedwait(() -> isready(ch), 5.0) == :ok ? take!(ch) : :still_open
    open_(ch) = !isready(ch)
    try
        a, a_end, a_in = peer(ticket(as(ada)), "page-a")
        b, b_end, _ = peer(ticket(as(bea)), "page-b")
        c, c_end, _ = peer(ticket(as(cy)), "page-c")
        d, d_end, _ = peer(ticket(as(dee)), "page-d")
        e, e_end, _ = peer(ticket(K.token_caller(kb, eve_token.token)), "page-e")
        @test timedwait(() -> length(only(K.collab_rooms("RF")).people) == 5, 5.0) == :ok
        @test timedwait(() -> Base.n_avail(a_in) >= 4, 5.0) == :ok    # the others' announcements
        told(a_in)
        spare = ticket(as(bea))                                     # a ticket not used yet
        K.set_member!(kb, "RF", bea, "")
        @test ended_by(b_end) == (K.COLLAB_ACCESS_ENDED, "You can no longer write in RF")
        @test !haskey(K.COLLAB_TICKETS, spare)
        # The others are told to drop Bea's page, direct connections to it included.
        @test timedwait(() -> isready(a_in), 5.0) == :ok && told(a_in) == [Dict("type" => "removed", "ids" => ["page-b"])]
        # A page cannot send that itself: what it publishes reaches the others as `publish`.
        K.HTTP.WebSockets.send(c, K.JSON.json(Dict("type" => "removed", "ids" => ["page-a"])))
        K.set_roles!(kb, cy, ["Reader"])                            # may look at work, not change it
        @test ended_by(c_end)[1] == K.COLLAB_ACCESS_ENDED
        K.set_disabled!(kb, dee, true)
        @test ended_by(d_end)[1] == K.COLLAB_ACCESS_ENDED
        K.revoke_token!(kb, eve_token.id)
        @test ended_by(e_end)[1] == K.COLLAB_ACCESS_ENDED
        # Ada was never touched: still in the room, alone now.
        @test open_(a_end)
        @test timedwait(() -> [p.name for p in only(K.collab_rooms("RF")).people] == [K.caller_name(as(ada))], 5.0) == :ok
        # Nothing more to end: a check finds no one.
        @test isempty(K.collab_recheck!(kb))
        close(a)
    finally
        close(server)
        close(kb)
    end
end

@zset "a notebook hub the knowledge base hosts" begin
    # Two hosted projects, each with a hub of its own at a host of its own. A stand-in for RF's hub hears
    # whose access ended.
    told = Channel{Any}(4)
    rfhub = K.HTTP.serve!("127.0.0.1", 0) do r
        put!(told, (K.HTTP.header(r, "X-Zemi-Hub-Secret"), r.target, K.JSON.parse(String(r.body))))
        K.HTTP.Response(200, "{}")
    end
    sh = shared_config(sign_up = :open, default_role = "Reader")
    # RF has an app beside its hub, at the same stand-in address.
    slate = K.SlateConfig(; host = "{project}.slate.kb.example.org", projects = ["RF", "OT"],
                          hubs = Dict("RF" => "http://127.0.0.1:$(K.HTTP.port(rfhub))"), secret = "s3cret",
                          apps = Dict("RF" => Dict("table" => "http://127.0.0.1:$(K.HTTP.port(rfhub))")))
    kb = open_kb(temp_config(; shared = sh, layers = Layer[], slate))
    K.ensure_roles!(kb)
    account(email) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, ["Learner"]); uid)
    ada, bea, cy = account("ada@x.org"), account("bea@x.org"), account("cy@x.org")
    K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
    K.create_project!(kb, "Other"; key = "OT", owner = ada, by = K.person("Ada"))
    K.set_member!(kb, "RF", bea, "contributor")
    host, othost = "rf.slate.kb.example.org", "ot.slate.kb.example.org"
    @test K.slate_project_at(slate, host) == "RF" && K.slate_project_at(slate, "elsewhere.example.org") === nothing
    rfsecret, otsecret = K.slate_hub_secret(slate, "RF"), K.slate_hub_secret(slate, "OT")
    @test !isempty(rfsecret) && rfsecret != otsecret && rfsecret != "s3cret"
    try
        session(uid) = K.start_session!(kb, uid, sh)
        req(method, target; host = "kb.example.org", cookie = "", headers = Pair{String,String}[], body = "") =
            K.HTTP.Request(method, target, ["Host" => host, (isempty(cookie) ? [] : ["Cookie" => cookie])..., headers...], body)
        go(r) = K.respond_service(kb, r; shared = true)
        loc(r) = K.HTTP.header(r, "Location", "")
        # Entering, on the knowledge base's host: signed out, to sign in; a hub that is not hosted, none;
        # not a contributor, refused; a member, a code for that project's hub.
        to(h, path = "/n/x") = K.HTTP.escapeuri("https://$h$path")
        @test startswith(loc(go(req("GET", "/hosted/enter?to=$(to(host))"))), "/auth/sign-in")
        @test go(req("GET", "/hosted/enter?to=$(to("nowhere.example.org"))"; cookie = "kb_session=$(session(bea))")).status == 404
        @test go(req("GET", "/hosted/enter?to=$(to(host))"; cookie = "kb_session=$(session(cy))")).status == 403
        @test go(req("GET", "/hosted/enter?to=$(to(othost))"; cookie = "kb_session=$(session(bea))")).status == 403
        r = go(req("GET", "/hosted/enter?to=$(to(host))"; cookie = "kb_session=$(session(bea))"))
        @test r.status == 302 && startswith(loc(r), "https://$host/.zemi/enter?code=")
        enter = loc(r)[length("https://$host")+1:end]
        # A code is redeemed only on its own project's host, once, for that hub's cookie.
        @test go(req("GET", enter; host = othost)).status == 400
        r2 = go(req("GET", "/hosted/enter?to=$(to(host))"; cookie = "kb_session=$(session(bea))"))
        enter = loc(r2)[length("https://$host")+1:end]
        r = go(req("GET", enter; host))
        @test r.status == 302 && loc(r) == "/n/x"
        hosted = first(split(K.HTTP.header(r, "Set-Cookie"), ';'))
        @test startswith(hosted, "zemi_hosted=") && occursin("Secure", K.HTTP.header(r, "Set-Cookie"))
        @test go(req("GET", enter; host)).status == 400
        # Caddy's check: who is asking, or sent to enter (a page) or refused (anything else).
        ok = go(req("GET", "/.zemi/check"; host, cookie = hosted))
        @test ok.status == 200 && K.HTTP.header(ok, "X-Zemi-User") == string(bea) && K.HTTP.header(ok, "X-Zemi-Project") == "RF"
        page = go(req("GET", "/.zemi/check"; host, headers = ["Accept" => "text/html", "X-Forwarded-Uri" => "/n/x"]))
        @test page.status == 302 && occursin("/hosted/enter?to=", loc(page))
        @test go(req("GET", "/.zemi/check"; host)).status == 401
        # Where a page goes once its person can no longer use the hub: it says so, links nowhere, and
        # clears what the browser keeps for the hub's host.
        gone = go(req("GET", "/.zemi/ended?why=member"; host))
        @test gone.status == 200 && occursin("no longer a member", String(gone.body)) && !occursin("<a ", String(gone.body))
        @test occursin("\"storage\"", K.HTTP.header(gone, "Clear-Site-Data")) && occursin("\"cache\"", K.HTTP.header(gone, "Clear-Site-Data"))
        @test !occursin("cookies", K.HTTP.header(gone, "Clear-Site-Data"))   # that would sign them out of the knowledge base
        @test startswith(K.HTTP.header(gone, "Set-Cookie"), "zemi_hosted=;") && occursin("Max-Age=0", K.HTTP.header(gone, "Set-Cookie"))
        @test occursin("sign-in", String(go(req("GET", "/.zemi/ended?why=signin"; host)).body))
        # RF's cookie does not open OT's hub.
        @test go(req("GET", "/.zemi/check"; host = othost, cookie = hosted)).status == 401
        # The knowledge base's own session does not open the hub, nor the hub's cookie the knowledge base.
        @test go(req("GET", "/.zemi/check"; host, cookie = "kb_session=$(session(bea))")).status == 401
        @test K.shared_caller(kb, req("GET", "/api/projects"; cookie = hosted)).via == :anonymous
        # A room ticket as the person, from the hub's own pages only.
        t = go(req("POST", "/.zemi/ticket"; host, cookie = hosted, headers = ["Origin" => "https://$host"], body = """{"document":"doc-1"}"""))
        j = K.JSON.parse(String(t.body))
        @test t.status == 200 && j["room"] == "RF/doc-1" && j["project"] == "RF" && length(j["ticket"]) == 48
        @test endswith(j["ws"], "/api/collab?ticket=" * j["ticket"])
        @test go(req("POST", "/.zemi/ticket"; host, cookie = hosted, headers = ["Origin" => "https://evil.example"], body = "{}")).status == 403
        # The hub itself, with its own secret: a ticket to a room as the project's server, its key vouched
        # for there from then on. Nothing without the secret, nor with another project's, nor for another
        # project's rooms.
        hk = "H"^40
        ask(secret; on = host) = go(req("POST", "/.zemi/hub-ticket"; host = on, headers = ["X-Zemi-Hub-Secret" => secret],
                                        body = """{"document":"doc-1","hub_key":"$hk"}"""))
        @test ask("nope").status == 403
        @test ask("s3cret").status == 403                  # the knowledge base's own secret is not a hub's
        @test ask(rfsecret; on = othost).status == 403     # nor is RF's hub OT's
        @test isempty(K.HOSTED_HUB_KEYS)
        r = ask(rfsecret)
        j = K.JSON.parse(String(r.body))
        @test r.status == 200 && j["room"] == "RF/doc-1" && j["name"] == "RF server"
        @test any(k -> k["key"] == hk && k["label"] == "server", j["hub_keys"])
        @test K.collab_admit(kb, j["ticket"]) !== nothing
        keys = K.JSON.parse(String(go(req("GET", "/.zemi/hub-keys"; host, headers = ["X-Zemi-Hub-Secret" => rfsecret])).body))["keys"]
        @test any(k -> k["key"] == hk && k["name"] == "RF server", keys)
        @test any(k -> k.key == hk, K.room_hub_keys(kb, "RF")) && !any(k -> k.key == hk, K.room_hub_keys(kb, "OT"))
        # With the notebook's card, its room has the title Working now shows, and where to drop in on the hub.
        r = go(req("POST", "/.zemi/hub-ticket"; host, headers = ["X-Zemi-Hub-Secret" => rfsecret],
                   body = """{"document":"doc-2","hub_key":"$hk","notebook":{"title":"Reef model","outline":["Data"],"address":"/hosted/open?name=model%2Fmodel.jl"}}"""))
        @test r.status == 200
        card = only(K.query(kb, "SELECT title, hub, address FROM room_notebooks WHERE room = ?", ("RF/doc-2",)))
        @test card.title == "Reef model" && card.hub == "hosted" && card.address == "/hosted/open?name=model%2Fmodel.jl"
        @test go(req("GET", "/.zemi/hub-keys"; host)).status == 403
        @test_throws ErrorException K.collab_ticket!(kb, K.hosted_server("RF"), "OT", "doc-1")
        empty!(K.HOSTED_HUB_KEYS)
        # RF's app: a host under the hub's, signed in to and checked like the hub, with a cookie and a
        # secret of its own, and none of the hub's business.
        apphost = "table.rf.slate.kb.example.org"
        @test K.slate_site_at(slate, apphost) == (; project = "RF", app = "table", host = apphost)
        @test K.slate_site_at(slate, "chess.rf.slate.kb.example.org") === nothing
        appsecret = K.slate_app_secret(slate, "RF", "table")
        @test !isempty(appsecret) && !(appsecret in (rfsecret, otsecret, "s3cret"))
        r = go(req("GET", "/hosted/enter?to=$(to(apphost, "/main"))"; cookie = "kb_session=$(session(bea))"))
        @test r.status == 302 && startswith(loc(r), "https://$apphost/.zemi/enter?code=")
        r = go(req("GET", loc(r)[length("https://$apphost")+1:end]; host = apphost))
        @test r.status == 302 && loc(r) == "/main"
        appcookie = first(split(K.HTTP.header(r, "Set-Cookie"), ';'))
        ok = go(req("GET", "/.zemi/check"; host = apphost, cookie = appcookie))
        @test ok.status == 200 && K.HTTP.header(ok, "X-Zemi-User") == string(bea) && K.HTTP.header(ok, "X-Zemi-Project") == "RF"
        page = go(req("GET", "/.zemi/check"; host = apphost, headers = ["Accept" => "text/html", "X-Forwarded-Uri" => "/main"]))
        @test page.status == 302 && occursin(K.HTTP.escapeuri("https://$apphost/main"), loc(page))
        @test go(req("POST", "/.zemi/ticket"; host = apphost, cookie = appcookie, headers = ["Origin" => "https://$apphost"], body = "{}")).status == 404
        @test go(req("POST", "/.zemi/hub-ticket"; host = apphost, headers = ["X-Zemi-Hub-Secret" => rfsecret],
                     body = """{"document":"doc-1","hub_key":"$hk"}""")).status == 404
        @test go(req("GET", "/.zemi/tls?domain=$apphost"; host = "127.0.0.1:8830")).status == 200
        # Taken off the project, the cookie no longer passes the check, the session is gone, and RF's hub
        # is told, with its own secret, to close the person's sockets.
        K.set_member!(kb, "RF", bea, "")
        @test go(req("GET", "/.zemi/check"; host, cookie = hosted)).status == 403     # lost access, not a lapsed sign-in
        @test all(s -> s.user_id != bea, values(K.HOSTED_SESSIONS))
        @test go(req("GET", "/.zemi/check"; host = apphost, cookie = appcookie)).status == 403
        # The hub and the app are each told, with their own secrets.
        heard = Set()
        for _ in 1:2
            timedwait(() -> isready(told), 10.0) == :ok && push!(heard, take!(told))
        end
        @test heard == Set([(rfsecret, "/api/collab/access-ended", Dict("users" => [string(bea)])),
                            (appsecret, "/api/access-ended", Dict("users" => [string(bea)]))])
        # The web server asks before getting a certificate on demand: yes for a hub's host only.
        @test go(req("GET", "/.zemi/tls?domain=$host"; host = "127.0.0.1:8830")).status == 200
        @test go(req("GET", "/.zemi/tls?domain=ot.slate.kb.example.org"; host = "127.0.0.1:8830")).status == 200
        @test go(req("GET", "/.zemi/tls?domain=evil.slate.kb.example.org"; host = "127.0.0.1:8830")).status == 404
        # On another host, `/.zemi/` is not a hub's.
        @test go(req("GET", "/.zemi/check"; cookie = hosted)).status != 200
    finally
        close(rfhub)
        close(kb)
    end
end

@zset "a project's chat, in its own thread and each notebook's, beside the notebook and on the project's page" begin
    sh = shared_config(sign_up = :open, default_role = "Reader")
    kb = open_kb(temp_config(; shared = sh, layers = Layer[], slate = K.SlateConfig(shared = true)))
    K.ensure_roles!(kb)
    account(email) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, ["Learner"]); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    ada, bea, cy, dee, eve = account("ada@x.org"), account("bea@x.org"), account("cy@x.org"), account("dee@x.org"), account("eve@x.org")
    K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
    foreach(u -> K.set_member!(kb, "RF", u, "contributor"), (bea, cy))
    K.set_member!(kb, "RF", dee, "viewer")
    name(u) = K.chat_author(as(u))
    # The project's own thread: read by whoever sees the project, written by its contributors.
    m = K.post_message!(kb, as(ada), "rf", "", "Morning all")
    @test m["author"] == name(ada) && m["thread"] == "" && m["project"] == "RF" && !m["agent"]
    @test only(K.chat_messages(kb, as(dee), "RF", "").messages)["text"] == "Morning all"
    @test_throws K.Refusal K.post_message!(kb, as(dee), "RF", "", "Hello")
    @test_throws K.Refusal K.chat_messages(kb, as(eve), "RF", "")
    @test_throws ErrorException K.post_message!(kb, as(ada), "RF", "", "   ")
    @test_throws ErrorException K.post_message!(kb, as(ada), "RF", "", "x"^(K.CHAT_TEXT_MAX + 1))
    # A notebook's thread is its room's: contributors only, and a message may point at one of its cells.
    n = K.post_message!(kb, as(bea), "RF", "doc-1", "Look at the fit"; cell = "fit")
    @test n["cell"] == "fit" && n["thread"] == "doc-1"
    @test_throws K.Refusal K.chat_messages(kb, as(dee), "RF", "doc-1")
    @test_throws ErrorException K.post_message!(kb, as(ada), "RF", "", "x"; cell = "fit")
    # A notebook shared with chosen people keeps its thread to them.
    K.room_notebook!(kb, as(ada), "RF", "doc-2"; title = "Draft", hub = "own")
    K.set_room_members!(kb, as(ada), "RF", "doc-2", [bea])
    K.post_message!(kb, as(bea), "RF", "doc-2", "Just us")
    @test_throws K.Refusal K.chat_messages(kb, as(cy), "RF", "doc-2")
    @test [t["thread"] for t in K.chat_threads(kb, as(cy), "RF")] == ["", "doc-1"]
    ts = K.chat_threads(kb, as(bea), "RF")
    @test [t["thread"] for t in ts] == ["", "doc-2", "doc-1"] && ts[2]["title"] == "Draft" && ts[2]["latest"]["text"] == "Just us"
    # Unread: others' messages after what one read last.
    @test K.chat_unread(kb, as(ada), "RF", "doc-1") == 1 && K.chat_unread(kb, as(ada), "RF", "") == 0
    K.chat_seen!(kb, as(ada), "RF", "doc-1", n["id"])
    @test K.chat_unread(kb, as(ada), "RF", "doc-1") == 0
    # Read back a page at a time, oldest first.
    foreach(i -> K.post_message!(kb, as(cy), "RF", "", "note $i"), 1:60)
    r = K.chat_messages(kb, as(ada), "RF", "")
    @test length(r.messages) == K.CHAT_PAGE && r.more && r.messages[end]["text"] == "note 60"
    earlier = K.chat_messages(kb, as(ada), "RF", ""; before = r.messages[1]["id"])
    @test length(earlier.messages) == 11 && !earlier.more && earlier.messages[1]["text"] == "Morning all"
    @test [x["text"] for x in K.chat_messages(kb, as(ada), "RF", ""; after = r.messages[end - 1]["id"]).messages] == ["note 60"]
    # Only its author deletes a message; it keeps its place, without its text.
    @test_throws K.Refusal K.delete_message!(kb, as(bea), m["id"])
    d = K.delete_message!(kb, as(ada), m["id"])
    @test d["deleted"] && d["text"] == ""
    @test K.chat_messages(kb, as(cy), "RF", ""; before = r.messages[1]["id"]).messages[1]["deleted"]
    # An agent posts for its person, under its own name, and the person deletes it.
    a = K.post_message!(kb, as(ada), "RF", "doc-1", "Fitted again"; agent = "Claude for Ada")
    @test a["author"] == "Claude for Ada" && a["agent"] && a["user_id"] == ada
    @test K.delete_message!(kb, as(ada), a["id"])["deleted"]
    # The project's page waits on its chat's version.
    v = K.chat_version("RF")
    waiting = @async K.wait_chat("RF", v; timeout = 5)
    K.post_message!(kb, as(bea), "RF", "", "Again")
    @test fetch(waiting) == v + 1 && K.wait_chat("RF", v + 1; timeout = 0.2) == v + 1
    # A conversation is kept as a record of the project; the chat stays as it was.
    id = K.chat_record!(kb, as(bea), "RF", "doc-1")
    rec = K.JSON.json(K.record_document(kb, id))
    @test occursin("Look at the fit", rec) && occursin("on cell `fit`", rec) && !occursin("Fitted again", rec)
    @test length(K.chat_messages(kb, as(bea), "RF", "doc-1").messages) == 2
    @test_throws K.Refusal K.chat_record!(kb, as(dee), "RF", "")

    # Beside the notebook: a page posts over its room's socket, as the person its ticket is for.
    ticket(u, doc) = K.collab_ticket!(kb, as(u), "RF", doc).ticket
    server = K.HTTP.listen!(K.service_handler(kb, req -> K.HTTP.Response(200, "plain")), "127.0.0.1", 0)
    function page(tk, doc)
        ready, inbox = Channel{Any}(1), Channel{Any}(100)
        @async try
            K.HTTP.WebSockets.open("ws://127.0.0.1:$(K.HTTP.port(server))/api/collab?ticket=$tk") do ws
                put!(ready, ws)
                for x in ws; put!(inbox, K.JSON.parse(String(x))); end
            end
        catch e
            isready(ready) || put!(ready, e)
        end
        ws = take!(ready)
        K.HTTP.WebSockets.send(ws, K.JSON.json(Dict("type" => "subscribe", "topics" => ["RF/$doc", "RF/$doc#chat"])))
        return ws, inbox
    end
    heard(inbox, kind) = timedwait(() -> isready(inbox), 5.0) == :ok ? (x = take!(inbox); x["type"] == kind ? x : heard(inbox, kind)) : nothing
    try
        pa, ain = page(ticket(ada, "doc-1"), "doc-1")
        pb, bin = page(ticket(bea, "doc-1"), "doc-1")
        pc, cin = page(ticket(cy, "doc-3"), "doc-3")
        sleep(0.3)
        K.HTTP.WebSockets.send(pa, K.JSON.json(Dict("type" => "chat", "thread" => "notebook", "text" => "From the page", "author" => "Mallory")))
        got = heard(bin, "chat")
        @test got !== nothing && got["message"]["author"] == name(ada) && got["message"]["text"] == "From the page" && got["message"]["thread"] == "doc-1"
        # The project's own thread reaches every room of the project; a notebook's, its room alone.
        K.HTTP.WebSockets.send(pa, K.JSON.json(Dict("type" => "chat", "thread" => "", "text" => "To everyone")))
        got = heard(cin, "chat")
        @test got !== nothing && got["message"]["text"] == "To everyone"
        # The thread so far, with what is unread, over the socket.
        K.HTTP.WebSockets.send(pb, K.JSON.json(Dict("type" => "chat-history", "thread" => "notebook")))
        h = heard(bin, "chat-history")
        @test h !== nothing && h["thread"] == "doc-1" && "From the page" in [x["text"] for x in h["messages"]]
        @test h["unread"]["notebook"] >= 1
        # A page deletes only what its person wrote.
        mine = K.chat_messages(kb, as(ada), "RF", "doc-1").messages[end]
        K.HTTP.WebSockets.send(pb, K.JSON.json(Dict("type" => "chat-delete", "id" => mine["id"])))
        @test heard(bin, "chat-error") !== nothing
        K.HTTP.WebSockets.send(pa, K.JSON.json(Dict("type" => "chat-delete", "id" => mine["id"])))
        got = heard(bin, "chat-deleted")
        @test got !== nothing && got["message"]["id"] == mine["id"] && got["message"]["deleted"]
        foreach(close, (pa, pb, pc))
    finally
        close(server)
        close(kb)
    end
end

@zset "the knowledge base as a notebook reads it: what its reader sees, by project, each document as it now is" begin
    sh = shared_config(sign_up = :open, default_role = "Reader")
    slate = K.SlateConfig(; host = "{project}.slate.kb.example.org", projects = ["RF"], secret = "s3cret")
    kb = open_kb(temp_config(; shared = sh, layers = Layer[], slate))
    K.ensure_roles!(kb)
    account(email) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, ["Learner"]); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    ada, bea, cy = account("ada@x.org"), account("bea@x.org"), account("cy@x.org")
    K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
    K.create_project!(kb, "Other"; key = "OT", owner = cy, by = K.person("Cy"))
    K.set_member!(kb, "RF", bea, "viewer")
    paper(id, title; access = "open") =
        K.execute!(kb, "INSERT INTO papers (doc_id, title, published, added_at, access) VALUES (?, ?, '2026-09-01', ?, ?)", (id, title, K.now_iso(), access))
    paper("2609.00001", "Reef patches"); paper("2609.00002", "Tides")
    paper("rec-reef-notes", "Reef notes"; access = "projects"); K.link_document!(kb, "rec-reef-notes", "RF")
    paper("rec-other", "Other notes"; access = "projects"); K.link_document!(kb, "rec-other", "OT")
    paper("doc-mine", "Ada's draft"; access = "private"); K.hold_document!(kb, "doc-mine", ada)
    K.library_add!(kb, "RF", "2609.00001"; why = "The method.", by = K.person("Ada"))
    ids(m) = sort!([d["id"] for d in m["documents"]])
    manifest(c; kw...) = K.dataset_manifest(kb, c, K.DatasetAsk(; kw...))
    try
        # Everything the reader may see, each with the projects it belongs to among theirs.
        m = manifest(as(ada))
        @test ids(m) == ["2609.00001", "2609.00002", "doc-mine", "rec-reef-notes"] && m["full"]
        byid = Dict(d["id"] => d for d in m["documents"])
        @test byid["2609.00001"]["libraries"] == ["RF"] && byid["rec-reef-notes"]["projects"] == ["RF"]
        @test byid["rec-reef-notes"]["kind"] == "record" && byid["2609.00002"]["year"] == "2026" && length(byid["2609.00002"]["fingerprint"]) == 64
        @test ids(manifest(as(bea))) == ["2609.00001", "2609.00002", "rec-reef-notes"]
        @test ids(manifest(as(cy))) == ["2609.00001", "2609.00002", "rec-other"]
        @test isempty(manifest(as(cy))["documents"][1]["libraries"])            # RF is not Cy's to know of
        # Asked for less: a project's, a kind, some ids.
        @test ids(manifest(as(bea); project = "RF")) == ["2609.00001", "rec-reef-notes"]
        @test ids(manifest(as(ada); kinds = ["record"])) == ["rec-reef-notes"]
        @test ids(manifest(as(ada); ids = Set(["2609.00002", "rec-other"]))) == ["2609.00002"]
        @test_throws K.Refusal manifest(as(cy); project = "RF")
        # Given the version it has, a reader is told only what changed since.
        same = K.dataset_manifest(kb, as(bea), K.DatasetAsk(); since = manifest(as(bea))["version"])
        @test !same["full"] && isempty(same["documents"]) && isempty(same["removed"])
        v = same["version"]
        K.unlink_document!(kb, "rec-reef-notes", "RF")
        K.library_add!(kb, "RF", "2609.00002"; by = K.person("Ada"))
        d = K.dataset_manifest(kb, as(bea), K.DatasetAsk(); since = v)
        @test d["version"] != v && ids(d) == ["2609.00002"] && d["removed"] == ["rec-reef-notes"]
        @test K.dataset_manifest(kb, as(ada), K.DatasetAsk(); since = v)["full"]   # Bea's version is not Ada's
        K.link_document!(kb, "rec-reef-notes", "RF")
        # The long poll answers when the listing changes, and only then.
        v = manifest(as(bea); project = "RF")["version"]
        @test K.wait_dataset(kb, as(bea), K.DatasetAsk(; project = "RF"), v; timeout = 0.3)["version"] == v
        waiting = @async K.wait_dataset(kb, as(bea), K.DatasetAsk(; project = "RF"), v; timeout = 10)
        sleep(0.2)
        K.tasks_changed!()                                                     # a change that does not touch it
        sleep(0.2)
        @test !istaskdone(waiting)
        K.execute!(kb, "UPDATE papers SET title = 'Reef patches, revised' WHERE doc_id = '2609.00001'"); K.note_changes!(["2609.00001"])
        w = fetch(waiting)
        @test w["version"] != v && w["changed"] == ["2609.00001"] && !w["full"]

        # A document's data, exported once as it now is, and again once it changes.
        doc = K.dataset_document(kb, as(bea), "rec-reef-notes")
        json = K.gunzip(read(doc.json))
        @test K.bytes2hex(K.sha256(json)) == doc.sha && K.JSON.parse(String(json))["paper"]["title"] == "Reef notes" && doc.vectors === nothing
        @test K.dataset_document(kb, as(bea), "rec-reef-notes").json == doc.json
        K.execute!(kb, "UPDATE papers SET title = 'Reef notes, kept' WHERE doc_id = 'rec-reef-notes'")
        again = K.dataset_document(kb, as(bea), "rec-reef-notes")
        @test again.fingerprint != doc.fingerprint && !isfile(doc.json) && isfile(again.json)
        @test_throws K.Refusal K.dataset_document(kb, as(cy), "rec-reef-notes")
        @test_throws K.Refusal K.dataset_document(kb, as(bea), "doc-mine")
        # Findings of the reader's projects; links only to what they see.
        K.execute!(kb, "INSERT INTO document_links (from_id, to_id, kind) VALUES (?, ?, 'refers'), (?, ?, 'refers')",
                   (K.paper_id(kb, "2609.00001"), K.paper_id(kb, "rec-other"), K.paper_id(kb, "2609.00001"), K.paper_id(kb, "2609.00002")))
        @test [l["to"] for l in K.dataset_links(kb, as(bea), K.DatasetAsk())] == ["2609.00002"]
        K.create_finding!(kb, "RF", "Reefs recover"; by = K.person("Ada"))
        @test [f["claim"] for f in K.dataset_findings(kb, as(bea))] == ["Reefs recover"] && isempty(K.dataset_findings(kb, as(cy)))

        # Over HTTP: a person with their session; the project's hosted hub with its secret, as its members.
        req(target; host = "kb.example.org", headers = Pair{String,String}[]) = K.HTTP.Request("GET", target, ["Host" => host, headers...])
        go(r) = K.respond_service(kb, r; shared = true)
        r = go(req("/api/dataset?project=RF"; headers = ["Cookie" => "kb_session=$(K.start_session!(kb, bea, sh))"]))
        @test r.status == 200 && ids(K.JSON.parse(String(r.body))) == ["2609.00001", "2609.00002", "rec-reef-notes"]
        @test go(req("/api/dataset")).status == 401
        host, secret = "rf.slate.kb.example.org", K.slate_hub_secret(slate, "RF")
        hub(target; s = secret) = go(req(target; host, headers = ["X-Zemi-Hub-Secret" => s]))
        @test hub("/.zemi/dataset"; s = "nope").status == 403
        h = K.JSON.parse(String(hub("/.zemi/dataset").body))
        @test ids(h) == ["2609.00001", "2609.00002", "rec-reef-notes"] && only(d for d in h["documents"] if d["id"] == "rec-reef-notes")["projects"] == ["RF"]
        g = hub("/.zemi/dataset/doc/rec-reef-notes")
        @test g.status == 200 && K.HTTP.header(g, "X-Zemi-Sha256") == again.sha
        @test hub("/.zemi/dataset/doc/rec-other").status == 404 && hub("/.zemi/dataset/doc/doc-mine").status == 404
        @test [f["claim"] for f in K.JSON.parse(String(hub("/.zemi/dataset/findings").body))["findings"]] == ["Reefs recover"]
    finally
        close(kb)
    end
end

@zset "who is working on which notebook, as each person and notebook lets it be seen" begin
    sh = shared_config(sign_up = :open, default_role = "Reader")
    kb = open_kb(temp_config(; shared = sh, layers = Layer[], slate = K.SlateConfig(shared = true)))
    K.ensure_roles!(kb)
    account(email) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, ["Learner"]); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    ada, bea, cy, dee, eve = account("ada@x.org"), account("bea@x.org"), account("cy@x.org"), account("dee@x.org"), account("eve@x.org")
    K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
    foreach(u -> K.set_member!(kb, "RF", u, "contributor"), (bea, cy))
    K.set_member!(kb, "RF", dee, "viewer")
    here(people...) = Dict("RF/doc-1" => [(; user_id = u, name = n, since = "2026-11-29T0$(i):00:00Z", server = false)
                                          for (i, (u, n)) in enumerate(people)])
    cards(viewer, presence) = K.working_now(kb, as(viewer); presence)
    two = here(ada => "Ada", bea => "Bea")

    # Nobody chose to be seen: no card, except for someone in the room.
    @test isempty(cards(dee, two))
    @test length(cards(ada, two)) == 1
    # Each chose: the most private choice holds. Visible: the names, no details.
    K.set_slate_settings!(kb, ada; show = "details", drop_in = "open")
    K.set_slate_settings!(kb, bea; show = "visible", drop_in = "ask")
    K.room_notebook!(kb, as(ada), "RF", "doc-1"; title = "Reef survey", outline = ["Data", "Bootstrap"], hub = "own")
    c = only(cards(dee, two))
    @test c.title == "Reef survey" && [p.name for p in c.people] == ["Ada", "Bea"] && c.others == 0
    @test c.details === nothing && c.drop_in == "ask" && c.hub == "own"
    # Both with details: the outline and who has written in it.
    K.set_slate_settings!(kb, bea; show = "details")
    c = only(cards(dee, two))
    @test c.details.outline == ["Data", "Bootstrap"] && c.details.contributors == ["ada@x.org"] && !c.details.shot
    # Someone who chose not to be seen is counted, never named, and holds the notebook back.
    three = here(ada => "Ada", bea => "Bea", cy => "Cy")
    @test isempty(cards(dee, three))
    # A notebook's own choice holds for everyone in it.
    K.room_notebook!(kb, as(ada), "RF", "doc-1"; title = "Reef survey", show = "visible", drop_in = "no")
    c = only(cards(dee, three))
    @test [p.name for p in c.people] == ["Ada", "Bea"] && c.others == 1 && c.details === nothing && c.drop_in == "no"
    K.room_notebook!(kb, as(ada), "RF", "doc-1"; title = "Reef survey", show = "off")
    @test isempty(cards(dee, two)) && length(cards(bea, two)) == 1
    # Someone who cannot see the project sees none of its notebooks.
    K.room_notebook!(kb, as(ada), "RF", "doc-1"; title = "Reef survey", outline = ["Data"], show = "details")
    @test isempty(cards(eve, two)) && length(cards(dee, two)) == 1
    # The project's hosted hub in the room is its server, not a person.
    c = only(cards(dee, merge(two, Dict("RF/doc-1" => [two["RF/doc-1"]; (; user_id = nothing, name = "RF server", since = "x", server = true)]))))
    @test c.server && length(c.people) == 2
    # Only a contributor says what a notebook is.
    @test_throws K.Refusal K.room_notebook!(kb, as(dee), "RF", "doc-1"; title = "Mine now")
    @test_throws ErrorException K.room_notebook!(kb, as(ada), "RF", "doc-1"; show = "everything")
    @test_throws ErrorException K.room_notebook!(kb, as(ada), "RF", "doc-1"; address = "https://elsewhere.example/n/x")
    @test_throws ErrorException K.set_slate_settings!(kb, ada; show = "loud")
    # Its latest figure, at most once a minute, seen by those who see it with details.
    png = UInt8[0x89, 0x50, 0x4e, 0x47, 1, 2, 3]
    @test K.room_shot!(kb, as(ada), "RF", "doc-1", png, "image/png")
    @test !K.room_shot!(kb, as(ada), "RF", "doc-1", UInt8[9], "image/png")
    @test_throws ErrorException K.room_shot!(kb, as(ada), "RF", "doc-1", png, "text/html")
    @test K.room_shot(kb, as(dee), "RF/doc-1"; presence = two).bytes == png
    @test K.room_shot(kb, as(eve), "RF/doc-1"; presence = two) === nothing
    K.room_notebook!(kb, as(ada), "RF", "doc-1"; title = "Reef survey", show = "visible")
    @test K.room_shot(kb, as(dee), "RF/doc-1"; presence = two) === nothing
    @test K.slate_settings(kb, cy) == (; show = "off", drop_in = "no")

    # Asking to join: Cy's ask reaches the pages in the room, the first answer decides, and Cy hears it.
    server = K.HTTP.listen!(K.service_handler(kb, req -> K.HTTP.Response(200, "plain")), "127.0.0.1", 0)
    # A page announces itself in the room; a hub's link to it does not.
    function page(uid; announce = true)
        tk = K.collab_ticket!(kb, as(uid), "RF", "doc-1").ticket
        inbox, ready = Channel{Any}(100), Channel{Any}(1)
        task = @async K.HTTP.WebSockets.open("ws://127.0.0.1:$(K.HTTP.port(server))/api/collab?ticket=$tk") do ws
            announce && K.HTTP.WebSockets.send(ws, K.JSON.json(Dict("type" => "publish", "topic" => "RF/doc-1",
                                                                       "data" => Dict("type" => "announce", "from" => "page-$uid"))))
            put!(ready, ws)
            for m in ws
                put!(inbox, K.JSON.parse(String(m)))
            end
        end
        bind(ready, task)
        return take!(ready), inbox
    end
    next(inbox) = timedwait(() -> isready(inbox), 5.0) == :ok ? take!(inbox) : nothing
    try
        h, _ = page(bea; announce = false)
        @test timedwait(() -> any(p -> p.room == "RF/doc-1", K.COLLAB_PEERS), 5.0) == :ok
        @test !haskey(K.room_presence(), "RF/doc-1")                           # a hub with the notebook loaded, nobody looking
        @test_throws "Nobody is in that notebook" K.knock!(kb, as(cy), "RF", "doc-1")
        a, a_in = page(ada)
        b, b_in = page(bea)
        @test timedwait(() -> length(get(K.room_presence(), "RF/doc-1", [])) == 2, 5.0) == :ok
        @test_throws K.Refusal K.knock!(kb, as(dee), "RF", "doc-1")          # a viewer cannot join, so cannot ask
        id = K.knock!(kb, as(cy), "RF", "doc-1")
        ka, kb_ = next(a_in), next(b_in)
        @test ka["type"] == "knock" && ka["id"] == id && ka["name"] == K.caller_name(as(cy)) && kb_["id"] == id
        @test K.knock_answer(as(cy), id) == "waiting" && K.knock_answer(as(bea), id) == "gone"
        K.HTTP.WebSockets.send(a, K.JSON.json(Dict("type" => "knock-answer", "id" => id, "answer" => "yes")))
        @test next(b_in)["type"] == "knock-answered" && next(a_in)["answer"] == "yes"
        K.HTTP.WebSockets.send(b, K.JSON.json(Dict("type" => "knock-answer", "id" => id, "answer" => "no")))
        @test timedwait(() -> K.knock_answer(as(cy), id) == "yes", 5.0) == :ok
        sleep(0.3)
        @test K.knock_answer(as(cy), id) == "yes"                             # the first answer holds
        close(a); close(b); close(h)
    finally
        close(server)
    end
    close(kb)
end

@zset "a hub learns which projects its person writes notebooks in, and which is the notebook's codebase's" begin
    sh = shared_config(sign_up = :open, default_role = "Reader")
    kb = open_kb(temp_config(; shared = sh, layers = Layer[], slate = K.SlateConfig(shared = true)))
    K.ensure_roles!(kb)
    account(email) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, ["Learner"]); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    ada, bea, dee = account("ada@x.org"), account("bea@x.org"), account("dee@x.org")
    K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
    K.create_project!(kb, "Archive"; key = "AR", owner = ada, by = K.person("Ada"))
    K.set_member!(kb, "RF", bea, "contributor"); K.set_member!(kb, "AR", bea, "contributor")
    K.set_member!(kb, "RF", dee, "viewer")
    code = K.add_codebase!(kb, mktempdir(); name = "Reef code")
    K.execute!(kb, "UPDATE papers SET remote = ? WHERE doc_id = ?", ("https://github.com/reefs/survey.git", code))
    K.link_codebase!(kb, K.project_id(kb, "RF"), K.paper_id(kb, code); by = "Ada")

    ps = K.collab_projects(kb, as(bea))
    @test [p.key for p in ps] == ["AR", "RF"] && !any(p -> p.codebase, ps)          # by name, none matched
    # The notebook's folder is a clone of the reef repository, by any of its addresses: that project first.
    for remote in ("git@github.com:reefs/survey.git", "https://github.com/reefs/survey", "https://github.com/reefs/survey.git")
        ps = K.collab_projects(kb, as(bea); remote)
        @test first(ps).key == "RF" && first(ps).codebase && !last(ps).codebase
    end
    rf = first(K.collab_projects(kb, as(bea); remote = "https://github.com/reefs/survey"))
    @test Set(m.name for m in rf.members) == Set(["ada@x.org", "bea@x.org", "dee@x.org"]) && !any(m -> hasproperty(m, :email), rf.members)
    # A viewer writes no notebooks in the project, so it is not offered.
    @test isempty(K.collab_projects(kb, as(dee)))
    close(kb)
end

@zset "a notebook shared with chosen people of its project admits and shows to them alone" begin
    sh = shared_config(sign_up = :open, default_role = "Reader")
    kb = open_kb(temp_config(; shared = sh, layers = Layer[], slate = K.SlateConfig(shared = true)))
    K.ensure_roles!(kb)
    account(email) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, ["Learner"]); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    ada, bea, cy, dee = account("ada@x.org"), account("bea@x.org"), account("cy@x.org"), account("dee@x.org")
    K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
    foreach(u -> K.set_member!(kb, "RF", u, "contributor"), (bea, cy))
    K.set_member!(kb, "RF", dee, "viewer")
    foreach(u -> K.set_slate_settings!(kb, u; show = "details", drop_in = "open"), (ada, bea, cy))

    # Ada shares it first, so it is hers; the whole project is in it until she chooses.
    K.room_notebook!(kb, as(ada), "RF", "doc-2"; title = "Draft", hub = "own")
    a = K.room_access(kb, as(cy), "RF", "doc-2")
    @test a.owner == ada && a.everyone && !a.may_change
    @test K.collab_ticket!(kb, as(cy), "RF", "doc-2").room == "RF/doc-2"
    held = K.collab_ticket!(kb, as(cy), "RF", "doc-2").ticket

    # Shared with Bea alone: Bea and Ada are admitted, Cy is not, and Cy's ticket lapses.
    @test_throws K.Refusal K.set_room_members!(kb, as(cy), "RF", "doc-2", [cy])        # not hers to change
    @test_throws ErrorException K.set_room_members!(kb, as(ada), "RF", "doc-2", [dee])   # a viewer writes no notebooks
    a = K.set_room_members!(kb, as(ada), "RF", "doc-2", [bea])
    @test a.members == [bea] && !a.everyone
    @test K.collab_ticket!(kb, as(bea), "RF", "doc-2").room == "RF/doc-2"
    @test K.collab_ticket!(kb, as(ada), "RF", "doc-2").room == "RF/doc-2"
    @test_throws K.Refusal K.collab_ticket!(kb, as(cy), "RF", "doc-2")
    @test K.collab_admit(kb, held) === nothing

    # Working now shows it to those it is shared with, and asking to join is for them too.
    in_room = Dict("RF/doc-2" => [(; user_id = ada, name = "Ada", since = "2026-11-29T01:00:00Z", server = false)])
    @test length(K.working_now(kb, as(bea); presence = in_room)) == 1
    @test isempty(K.working_now(kb, as(cy); presence = in_room))
    @test_throws "Nobody is in that notebook" K.knock!(kb, as(cy), "RF", "doc-2")

    # Back to the whole project.
    @test K.set_room_members!(kb, as(ada), "RF", "doc-2", Int[]).everyone
    @test K.collab_ticket!(kb, as(cy), "RF", "doc-2").room == "RF/doc-2"
    # A room nobody owns yet is taken by whoever chooses for it first, at sharing time.
    @test K.set_room_members!(kb, as(bea), "RF", "doc-3", [cy]).owner == bea
    close(kb)
end

@zset "a hosted project's page lists the notebooks its hub keeps, each opened through the hub's sign-in" begin
    hub = K.HTTP.serve!("127.0.0.1", 0) do r
        r.target == "/api/hosted/notebooks" || return K.HTTP.Response(404)
        K.HTTP.Response(200, K.JSON.json(Dict("hosted" => true, "notebooks" => [
            Dict("name" => "survey.jl", "title" => "Reef survey", "changed" => 1.7e9, "people" => ["Ada"], "open" => "survey"),
            Dict("name" => "tide gauges.jl", "title" => "", "changed" => 1.6e9, "people" => String[], "open" => "")])))
    end
    try
        sh = shared_config(sign_up = :open, default_role = "Reader")
        slate = K.SlateConfig(; host = "{project}.slate.kb.example.org", projects = ["RF", "OT"],
                              hubs = Dict("RF" => "http://127.0.0.1:$(K.HTTP.port(hub))"), secret = "s3cret")
        kb = open_kb(temp_config(; shared = sh, layers = Layer[], slate))
        base = kb.config.shared.base_url
        r = K.hosted_project_notebooks(kb, "rf")
        @test r.hosted && isempty(r.error) && [n.title for n in r.notebooks] == ["Reef survey", ""] && first(r.notebooks).people == ["Ada"]
        @test first(r.notebooks).open == base * "/hosted/enter?to=" * K.HTTP.escapeuri("https://rf.slate.kb.example.org/hosted/open?name=survey.jl")
        @test last(r.notebooks).open == base * "/hosted/enter?to=" * K.HTTP.escapeuri("https://rf.slate.kb.example.org/hosted/open?name=tide%20gauges.jl")
        @test r.new == base * "/hosted/enter?to=" * K.HTTP.escapeuri("https://rf.slate.kb.example.org/#new")
        # A hosted project whose hub has no address here, and a project that is not hosted.
        o = K.hosted_project_notebooks(kb, "OT")
        @test o.hosted && isempty(o.notebooks) && !isempty(o.error)
        @test !K.hosted_project_notebooks(kb, "XX").hosted
        close(kb)
    finally
        close(hub)
    end
end

@zset "the [slate] section of the config" begin
    @test !K.slate_hosted(K.slate_config(Dict{String,Any}()))
    s = K.slate_config(Dict{String,Any}("shared" => true, "hosted" => Dict{String,Any}("host" => "{project}.Slate.example.org",
        "projects" => ["wt", "POK"], "hubs" => Dict("wt" => "http://127.0.0.1:8795/"), "secret" => "file:/tmp/x")))
    @test s.shared && K.slate_hosted(s) && s.projects == ["WT", "POK"] && s.hubs == Dict("WT" => "http://127.0.0.1:8795")
    @test K.slate_host(s, "POK") == "pok.slate.example.org"
    bad(sl) = try K.validate(Config(; slate = sl)); false catch e; e isa ErrorException end
    @test bad(K.SlateConfig(; host = "{project}.slate.example.org", projects = String[], secret = "x"))
    @test bad(K.SlateConfig(; host = "slate.example.org", projects = ["WT", "POK"], secret = "x"))   # one host for two
    @test bad(K.SlateConfig(; host = "{project}.slate.example.org", projects = ["WT"]))            # no secret
    @test bad(K.SlateConfig(; host = "{project}.slate.example.org", projects = ["WT"], secret = "x", hubs = Dict("XX" => "http://a")))
    @test !bad(K.SlateConfig(; host = "{project}.slate.example.org", projects = ["WT", "POK"], secret = "x",
                             hubs = Dict("WT" => "http://127.0.0.1:8795")))
    # The knowledge base running the hubs: folders on this machine, a name per project, and a local port each.
    c = K.slate_config(Dict{String,Any}("hosted" => Dict{String,Any}("host" => "{project}.slate.example.org", "projects" => ["WT"],
        "hubs" => Dict("WT" => "http://127.0.0.1:8795"), "secret" => "x",
        "containers" => Dict{String,Any}("boxes" => "/srv/boxes", "kaimon" => "/srv/Kaimon", "slate" => "/srv/KaimonSlate.jl",
                                         "memory" => "4G", "cpus" => 2, "idle_minutes" => 15))))
    @test c.containers.boxes == "/srv/boxes" && c.containers.memory == "4g" && c.containers.cpus == 2.0 && c.containers.idle_minutes == 15.0
    @test K.hub_port(c, "WT") == 8795 && !bad(c)
    hosted(; hubs = Dict("WT" => "http://127.0.0.1:8795"), kw...) = K.SlateConfig(; host = "{project}.slate.example.org", projects = ["WT"],
        secret = "x", hubs, containers = K.HubContainers(; boxes = "/srv/boxes", kaimon = "/srv/k", slate = "/srv/s", kw...))
    @test !bad(hosted())
    @test bad(hosted(; boxes = "boxes"))                                   # a relative folder
    @test bad(hosted(; name = "slate-hub"))                                # one name for every project
    @test bad(hosted(; hubs = Dict("WT" => "http://10.0.0.5:8795")))       # a hub it runs listens on this machine
    @test bad(hosted(; hubs = Dict{String,String}()))
    # A project's apps, beside its hub, at hosts under the hub's.
    a = K.slate_config(Dict{String,Any}("hosted" => Dict{String,Any}("host" => "{project}.slate.example.org", "projects" => ["POK"],
        "secret" => "x", "apps" => Dict("pok" => Dict("Table" => "http://127.0.0.1:8797/")))))
    @test a.apps == Dict("POK" => Dict("table" => "http://127.0.0.1:8797")) && !bad(a)
    @test K.slate_app_host(a, "POK", "table") == "table.pok.slate.example.org"
    @test K.slate_project_at(a, "table.pok.slate.example.org") == "POK" && K.slate_project_at(a, "pok.slate.example.org") == "POK"
    app(apps) = K.SlateConfig(; host = "{project}.slate.example.org", projects = ["POK"], secret = "x", apps)
    @test bad(app(Dict("WT" => Dict("table" => "http://127.0.0.1:8797"))))       # not a hosted project
    @test bad(app(Dict("POK" => Dict("the table" => "http://127.0.0.1:8797"))))  # not a host's label
    @test bad(app(Dict("POK" => Dict("table" => "127.0.0.1:8797"))))             # not an address
end

@zset "the knowledge base runs hosted hubs in containers, started on demand and stopped when idle" begin
    boxes = mktempdir()
    hc = K.HubContainers(; boxes, kaimon = "/srv/Kaimon", slate = "/srv/KaimonSlate.jl", uid = Int(stat(boxes).uid), idle_minutes = 30)
    slate = K.SlateConfig(; host = "{project}.slate.kb.example.org", projects = ["RF"], hubs = Dict("RF" => "http://127.0.0.1:8795"),
                          secret = "s3cret", containers = hc)
    box = joinpath(boxes, "rf")
    # The container: limited, its project's box and the sources read-only, its port on this machine alone,
    # and the hub's secret in a file rather than on the command line.
    a = K.hub_docker_args(slate, "RF", :hub)
    @test a[1] == "-d" && "127.0.0.1:8795:8795" in a && "--read-only" in a && "no-new-privileges" in a && "--cap-drop" in a
    @test "/srv/Kaimon:/src/Kaimon:ro" in a && "$box/notebooks:/notebooks" in a && "$(K.HUB_SCRIPTS):/scripts:ro" in a
    @test "HUB_PROJECT=RF" in a && "KAIMONSLATE_HOSTED_CHECK=https://rf.slate.kb.example.org/.zemi/check" in a
    @test !any(x -> occursin(K.slate_hub_secret(slate, "RF"), x), a) && joinpath(box, "hub-secret.env") in a
    u = K.hub_docker_args(slate, "RF", :setup)
    @test u[1] == "--rm" && last(u) == "/scripts/setup.jl" && !any(x -> occursin(":8795", x), u)
    # A stand-in for Docker and the hub.
    calls, status, up, made, built = Vector{String}[], Ref(""), Ref(false), Ref(""), Ref(false)
    people, busy = Ref(String[]), Ref(false)
    ok = (; ok = true, out = "", err = "")
    K.DOCKER[] = function (args)
        push!(calls, args)
        args[1] == "inspect" && return (; ok = !isempty(status[]), out = status[] * " " * made[] * "\n", err = "")
        args[1:2] == ["image", "inspect"] && return (; ok = built[], out = "", err = "")
        args[1] == "build" && (built[] = true)
        args[1] == "rm" && (status[] = "")
        if args[1] == "run" && "/scripts/setup.jl" in args
            write(joinpath(box, "env", "Manifest.toml"), "")
        elseif args[1] == "run"
            status[] = "running"; up[] = true; made[] = args[end - 3]
        elseif args[1] == "start"
            status[] = "running"; up[] = true
        elseif args[1] == "stop"
            status[] = "exited"; up[] = false
        end
        return ok
    end
    K.HUB_ANSWERS[] = address -> up[] ? Dict{String,Any}("notebooks" => [Dict{String,Any}("name" => "survey.jl", "people" => people[])],
                                                           "busy" => busy[]) : nothing
    sh = shared_config(sign_up = :open, default_role = "Reader")
    kb = open_kb(temp_config(; shared = sh, layers = Layer[], slate))
    try
        K.ensure_roles!(kb)
        ada = K.sign_in!(kb, sh, "Campus", "ada@x.org"; email = "ada@x.org", verified = true)
        K.set_roles!(kb, ada, ["Learner"])
        K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
        cookie = "kb_session=" * K.start_session!(kb, ada, sh)
        req(target) = K.HTTP.Request("GET", target, ["Host" => "kb.example.org", "Cookie" => cookie], "")
        go(r) = K.respond_service(kb, r; shared = true)
        # Asleep, its notebooks are read from its box; entering starts it and waits.
        mkpath(joinpath(box, "notebooks", "RF"))
        write(joinpath(box, "notebooks", "RF", "survey.jl"), "#%% md id=intro\n@md\"\"\"\n# Reef survey\n\"\"\"\n")
        nbs = K.hosted_project_notebooks(kb, "RF")
        @test nbs.asleep && only(nbs.notebooks).title == "Reef survey" && isempty(only(nbs.notebooks).people)
        r = go(req("/hosted/enter?to=" * K.HTTP.escapeuri("https://rf.slate.kb.example.org/hosted/open?name=survey.jl")))
        @test r.status == 200 && occursin("Starting RF's notebooks", String(r.body))
        @test timedwait(() -> K.hub_state("RF").state == :up, 10.0) == :ok
        # The first time, its box is made, its environment built, then the container made.
        @test isfile(joinpath(box, "env", "Manifest.toml")) && isdir(joinpath(box, "notebooks", "RF", "rooms"))
        @test filemode(joinpath(box, "hub-secret.env")) & 0o077 == 0
        @test read(joinpath(box, "hub-secret.env"), String) == "KAIMONSLATE_HOSTED_SECRET=$(K.slate_hub_secret(slate, "RF"))\n"
        # The first time, the hub's image is built too, tagged by its Dockerfile.
        @test [c[1] for c in calls] == ["image", "image", "build", "run", "inspect", "run"]
        @test calls[3][3] == K.hub_image(hc) && startswith(K.hub_image(hc), "zemi-slate-hub:") && "/scripts/setup.jl" in calls[4]
        @test calls[6][2] == "-d" && K.hub_image(hc) in calls[6]
        ready = K.JSON.parse(String(go(req("/hosted/ready?project=RF")).body))
        @test ready["ready"] && ready["state"] == "up"
        # Up, entering goes on to the hub, and its cookie passes the check.
        r = go(req("/hosted/enter?to=" * K.HTTP.escapeuri("https://rf.slate.kb.example.org/")))
        @test r.status == 302
        host = "rf.slate.kb.example.org"
        hosted = first(split(K.HTTP.header(go(K.HTTP.Request("GET", replace(K.HTTP.header(r, "Location"), "https://$host" => ""), ["Host" => host], "")), "Set-Cookie"), ';'))
        check(accept) = go(K.HTTP.Request("GET", "/.zemi/check", ["Host" => host, "Cookie" => hosted, "Accept" => accept, "X-Forwarded-Uri" => "/n/table"], ""))
        @test check("text/html").status == 200
        # Idle: kept while used recently, a page is open, or a cell runs; stopped after idle_minutes.
        later = time() + 31 * 60
        @test isempty(K.stop_idle_hubs!(kb))
        people[] = ["Ada"]
        @test isempty(K.stop_idle_hubs!(kb; now = later))
        people[] = String[]; busy[] = true
        @test isempty(K.stop_idle_hubs!(kb; now = later))
        busy[] = false
        @test K.stop_idle_hubs!(kb; now = later + 31 * 60) == ["RF"] && K.hub_state("RF").state == :stopped && last(calls)[1] == "stop"
        # Asleep, a page on the hub's host is sent to enter, which starts it; its other requests wait.
        asleep = check("text/html")
        @test asleep.status == 302 && occursin("/hosted/enter?to=" * K.HTTP.escapeuri("https://$host/n/table"), K.HTTP.header(asleep, "Location"))
        @test check("application/json").status == 503
        # Started again, the container it has is started, and its environment is not built again.
        empty!(calls)
        wait(K.start_hub!(kb, "RF"))
        @test [c[1] for c in calls] == ["image", "inspect", "start"] && K.hub_state("RF").state == :up
        # A container made from another image is made again from the one run now.
        made[] = "julia:1.13"; empty!(calls)
        wait(K.start_hub!(kb, "RF"))
        @test [c[1] for c in calls] == ["image", "inspect", "rm", "run"] && made[] == K.hub_image(hc)
        @test check("text/html").status == 200
        # The page waiting on a start shows the latest line the container wrote, without its colours.
        K.DOCKER[] = args -> (; ok = true, out = "\e[32mPrecompiling KaimonSlate\e[0m\n┌ Info: Kaimon Slate hub\n└ @ Main hub.jl:9\n", err = "")
        @test K.hub_log_line(hc, "RF", :loading) == "┌ Info: Kaimon Slate hub"
        @test K.hub_log_line(hc, "RF", :folder) == ""
    finally
        K.DOCKER[] = K._docker_cli
        K.HUB_ANSWERS[] = K._hub_answers_http
        lock(() -> (empty!(K.HUB_STATES); empty!(K.HUB_ACTIVE); empty!(K.HUB_UP)), K.HUB_LOCK)
        close(kb)
    end
end

@zset "an asleep hub's notebooks are listed from its box, imported ones in their folders" begin
    dir = mktempdir()
    write(joinpath(dir, "survey.jl"), "#%% md id=intro\n# Survey\n")
    mkpath(joinpath(dir, "rooms")); write(joinpath(dir, "rooms", "copy.jl"), "")
    mkpath(joinpath(dir, ".uploads")); write(joinpath(dir, ".uploads", "model.jl"), "")
    model = mkpath(joinpath(dir, "reef_model", "notebooks"))
    write(joinpath(dir, "reef_model", ".slatebundle.json"), """{"env": ".", "notebook": "notebooks/model.jl"}""")
    write(joinpath(model, "model.jl"), "#%% md id=intro\n# Reef model\n")
    # A folder whose marker names nothing in it, or a notebook outside it, lists nothing.
    mkpath(joinpath(dir, "odd")); write(joinpath(dir, "odd", ".slatebundle.json"), """{"notebook": "../survey.jl"}""")
    @test sort(K.box_notebook_files(dir)) == ["reef_model/notebooks/model.jl", "survey.jl"]
end

@zset "hosted hubs run as pods in a cluster, started on demand and stopped when idle" begin
    boxes = mktempdir()
    tokenfile = joinpath(mktempdir(), "token")
    write(tokenfile, "tok\n")
    # From the config: the hubs' addresses follow from their Services, and their sources are in the image.
    slate = K.slate_config(Dict("hosted" => Dict("host" => "{project}.slate.kb.example.org", "projects" => ["RF"], "secret" => "s3cret",
        "containers" => Dict("boxes" => boxes, "image" => "registry.example.org/g/hub:1", "memory" => "4g", "cpus" => 2,
            "kubernetes" => Dict("api" => "https://rancher.example.org/k8s/clusters/c-1/", "token" => "file:$tokenfile",
                                 "namespace" => "kb", "claim" => "hub-boxes", "pull_secret" => "registry")))))
    hc = slate.containers
    @test hc.cluster.api == "https://rancher.example.org/k8s/clusters/c-1" && K.hub_runtime(hc) === hc.cluster
    @test slate.hubs["RF"] == "http://zemi-slate-rf:8795" && K.hub_port(slate, "RF") == 8795
    @test K.validate(Config(; slate)) isa Config
    bad(c) = try K.validate(Config(; slate = K.SlateConfig(; slate.host, slate.projects, slate.hubs, slate.secret, containers = c))); false catch e; e isa ErrorException end
    @test bad(K.HubContainers(; boxes, cluster = hc.cluster))                                       # no image
    @test bad(K.HubContainers(; boxes, hc.image, cluster = K.HubCluster(; hc.cluster.api, hc.cluster.token, namespace = "kb")))   # no claim
    @test bad(K.HubContainers(; boxes, hc.image, name = "Slate_{project}", cluster = hc.cluster))
    @test K.kube_memory("4g") == "4Gi" && K.kube_memory("512m") == "512Mi"
    # The hub's pod: its own project's folders only, read-only root, no capabilities nor API token, as the
    # knowledge base's own user, its secret from the Secret.
    o = K.hub_objects(slate, "RF")
    pod = o.deployment["spec"]["template"]["spec"]
    c = only(pod["containers"])
    @test c["image"] == "registry.example.org/g/hub:1" && c["command"][end] == "/scripts/hub.jl"
    @test [m["subPath"] for m in c["volumeMounts"] if m["name"] == "boxes"] == ["rf/env", "rf/depot", "rf/home", "rf/notebooks"]
    @test pod["volumes"][1]["persistentVolumeClaim"]["claimName"] == "hub-boxes" && pod["imagePullSecrets"] == [Dict("name" => "registry")]
    @test pod["automountServiceAccountToken"] == false && pod["securityContext"]["runAsNonRoot"]
    @test c["securityContext"]["runAsUser"] == c["securityContext"]["runAsGroup"] == Int(K._my_uid())
    @test c["securityContext"]["readOnlyRootFilesystem"] && c["securityContext"]["capabilities"]["drop"] == ["ALL"]
    @test c["resources"]["limits"] == Dict("cpu" => "2.0", "memory" => "4Gi")
    @test c["resources"]["requests"] == Dict("cpu" => "1.0", "memory" => "4Gi")
    # A project of its own size: more memory, and no CPU limit, so it uses what of the node's CPU is free.
    big = K.SlateConfig(; slate.host, slate.projects, slate.hubs, slate.secret,
        containers = K.HubContainers(; boxes, hc.image, memory = "4g", cpus = 2, cluster = hc.cluster,
                                     projects = Dict("RF" => Dict{String,Any}("memory" => "16g", "cpus" => 0, "cpus_request" => 2))))
    r = only(K.hub_objects(big, "RF").deployment["spec"]["template"]["spec"]["containers"])["resources"]
    @test r["limits"] == Dict("memory" => "16Gi") && r["requests"] == Dict("cpu" => "2.0", "memory" => "4Gi")
    @test K.validate(Config(; slate = big)) isa Config
    @test bad(K.HubContainers(; boxes, hc.image, cluster = hc.cluster, projects = Dict("XX" => Dict{String,Any}("memory" => "1g"))))
    @test bad(K.HubContainers(; boxes, hc.image, cluster = hc.cluster, projects = Dict("RF" => Dict{String,Any}("disk" => "1g"))))
    env = Dict(e["name"] => e["value"] for e in c["env"])
    @test env["HUB_PROJECT"] == "RF" && env["HUB_PORT"] == "8795" && env["KAIMONSLATE_HOSTED_CHECK"] == "https://rf.slate.kb.example.org/.zemi/check"
    @test !any(e -> occursin(K.slate_hub_secret(slate, "RF"), e["value"]), c["env"])
    @test c["envFrom"] == [Dict("secretRef" => Dict("name" => "zemi-slate-rf-secret"))]
    @test o.secret["stringData"]["KAIMONSLATE_HOSTED_SECRET"] == K.slate_hub_secret(slate, "RF")
    @test o.job["spec"]["template"]["spec"]["restartPolicy"] == "Never" && !haskey(only(o.job["spec"]["template"]["spec"]["containers"]), "ports")
    # A stand-in for the cluster's API, keeping what it is given by path, and the hub.
    objects, calls, up = Dict{String,Any}(), Tuple{String,String}[], Ref(false)
    box = joinpath(boxes, "rf")
    K.KUBE[] = function (t, method, path, body; content_type = "application/json", query = "")
        @assert t.token == "tok" && t.api == hc.cluster.api
        push!(calls, (method, path))
        if method == "PATCH" && content_type == "application/apply-patch+yaml"
            object = deepcopy(body)
            if object["kind"] == "Job"                      # it builds the environment, in the box both see
                write(joinpath(box, "env", "Manifest.toml"), "")
                object["status"] = Dict("succeeded" => 1)
            end
            object["kind"] == "Deployment" && (up[] = true)
            objects[path] = object
            return (; status = 200, body = object)
        elseif method == "PATCH"
            objects[replace(path, "/scale" => "")]["spec"]["replicas"] = body["spec"]["replicas"]
            up[] = false
            return (; status = 200, body = Dict())
        elseif method == "DELETE"
            return haskey(objects, path) ? (delete!(objects, path); (; status = 200, body = Dict())) : (; status = 404, body = Dict("message" => "gone"))
        elseif endswith(path, "/pods")
            return (; status = 200, body = Dict("items" => [Dict("metadata" => Dict("name" => "zemi-slate-rf-1", "creationTimestamp" => "2026-01-01T00:00:00Z"))]))
        elseif endswith(path, "/log")
            return (; status = 200, body = "Precompiling KaimonSlate\n┌ Info: hosted hub up\n")
        end
        return haskey(objects, path) ? (; status = 200, body = objects[path]) : (; status = 404, body = Dict("message" => "not found"))
    end
    K.KUBE_POLL_SECONDS[] = 0.01
    K.HUB_ANSWERS[] = address -> up[] ? Dict{String,Any}("notebooks" => Any[], "busy" => false) : nothing
    sh = shared_config(sign_up = :open, default_role = "Reader")
    kb = open_kb(temp_config(; shared = sh, layers = Layer[], slate))
    deployment = "/apis/apps/v1/namespaces/kb/deployments/zemi-slate-rf"
    try
        # The first start builds the environment with a Job, then makes the hub's Secret, Service and Deployment.
        wait(K.start_hub!(kb, "RF"))
        @test K.hub_state("RF").state == :up
        @test [c for c in calls if c[1] == "PATCH"] == [("PATCH", "/apis/batch/v1/namespaces/kb/jobs/zemi-slate-rf-setup"),
            ("PATCH", "/api/v1/namespaces/kb/secrets/zemi-slate-rf-secret"), ("PATCH", "/api/v1/namespaces/kb/services/zemi-slate-rf"),
            ("PATCH", deployment)]
        @test isdir(joinpath(box, "notebooks", "RF", "rooms")) && objects[deployment]["spec"]["replicas"] == 1
        @test K.hub_log_line(hc, "RF", :loading) == "┌ Info: hosted hub up"
        # Idle, it is scaled to no pods; started again, the environment is not built again.
        @test K.stop_idle_hubs!(kb; now = time() + 31 * 60) == ["RF"] && objects[deployment]["spec"]["replicas"] == 0
        @test last(calls) == ("PATCH", deployment * "/scale")
        empty!(calls)
        wait(K.start_hub!(kb, "RF"))
        @test K.hub_state("RF").state == :up && objects[deployment]["spec"]["replicas"] == 1
        @test !any(c -> occursin("/jobs/", c[2]), calls)
        # A build that fails says why, from its pod's log.
        rm(joinpath(box, "env", "Manifest.toml")); up[] = false
        lock(() -> empty!(K.HUB_STATES), K.HUB_LOCK)
        good = K.KUBE[]
        K.KUBE[] = function (t, method, path, body; kw...)
            r = good(t, method, path, body; kw...)
            occursin("/jobs/", path) && r.status == 200 && r.body isa AbstractDict && haskey(r.body, "status") &&
                (r.body["status"] = Dict("failed" => 1))
            return r
        end
        wait(K.start_hub!(kb, "RF"))
        @test K.hub_state("RF").state == :failed && occursin("hosted hub up", K.hub_state("RF").error)
    finally
        K.KUBE[] = K._kube_http
        K.KUBE_POLL_SECONDS[] = 2.0
        K.HUB_ANSWERS[] = K._hub_answers_http
        lock(() -> (empty!(K.HUB_STATES); empty!(K.HUB_ACTIVE); empty!(K.HUB_UP)), K.HUB_LOCK)
        close(kb)
    end
end

@zset "a hosted project's box is given to the container's user and left readable" begin
    # The container's user is another uid than the knowledge base's: a box the knowledge base made is
    # given to it and opened to reading in one step, made under whatever umask; given, it is left alone.
    boxes = mktempdir()
    me = Int(stat(boxes).uid)
    hc = K.HubContainers(; boxes, kaimon = "/srv/k", slate = "/srv/s", uid = me + 1)
    slate = K.SlateConfig(; host = "{project}.slate.kb.example.org", projects = ["RF"], hubs = Dict("RF" => "http://127.0.0.1:8795"),
                          secret = "s3cret", containers = hc)
    calls = Vector{String}[]
    K.DOCKER[] = args -> (push!(calls, args); (; ok = true, out = "", err = ""))
    try
        K.prepare_box!(slate, "RF")
        run = last(calls)
        @test run[1:3] == ["run", "--rm", "--user"] && "$(K.hub_box(hc, "RF")):/box" in run
        @test occursin("chown -R $(me + 1):$(me + 1) /box/env", last(run)) && occursin("chmod -R u+rwX,go+rX /box/env", last(run))
        # Folders no longer the knowledge base's own and readable count as given: no second run.
        K.DOCKER[] = args -> (push!(calls, args); (; ok = true, out = "", err = ""))
        empty!(calls)
        K.prepare_box!(K.SlateConfig(; slate.host, slate.projects, slate.hubs, slate.secret,
                                     containers = K.HubContainers(; boxes, kaimon = "/srv/k", slate = "/srv/s", uid = me)), "RF")
        @test isempty(calls)
    finally
        K.DOCKER[] = K._docker_cli
    end
end

@zset "a hosted project's notebooks are kept in the content, with every revision" begin
    boxes = mktempdir()
    hc = K.HubContainers(; boxes, kaimon = "/srv/k", slate = "/srv/s", uid = Int(stat(boxes).uid))
    slate = K.SlateConfig(; host = "{project}.slate.kb.example.org", projects = ["RF"], hubs = Dict("RF" => "http://127.0.0.1:8795"),
                          secret = "s3cret", containers = hc)
    sh = shared_config(sign_up = :open, default_role = "Reader")
    kb = open_kb(temp_config(; shared = sh, layers = Layer[], slate))
    K.HUB_ANSWERS[] = address -> nothing
    try
        K.ensure_roles!(kb)
        ada = K.sign_in!(kb, sh, "Campus", "ada@x.org"; email = "ada@x.org", verified = true)
        K.set_roles!(kb, ada, ["Learner"])
        K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
        dir = K.box_notebooks(hc, "RF")
        kept = K.project_notebooks_dir(kb.config, "RF")
        nb(text) = "#%% md id=intro\n# Reef survey\n\n$text\n\n# Slate.config\n#   docid = reef-1\n"
        mkpath(joinpath(dir, "rooms"))
        write(joinpath(dir, "survey.jl"), nb("First count"))
        # Not the project's: a joined copy, a hidden file, and a link a cell could point anywhere.
        write(joinpath(dir, "rooms", "joined.jl"), "someone's own")
        write(joinpath(dir, ".cache"), "x")
        secret = joinpath(mktempdir(), "secret.toml")
        write(secret, "key = 1")
        symlink(secret, joinpath(dir, "leak.jl"))
        @test K.read_kept(joinpath(dir, "leak.jl")) === nothing
        @test K.read_kept(joinpath(dir, "survey.jl"); owner = UInt32(stat(dir).uid + 1)) === nothing
        # Ada is in the notebook's room. A change is taken once it has been still for two minutes.
        t = 1.9e9
        K.note_presence!(; now = t, presence = Dict("RF/reef-1" => [(; user_id = ada, name = "Ada", since = t, server = false)]))
        @test isempty(K.take_revisions!(kb, "RF"; now = t))
        @test isempty(K.take_revisions!(kb, "RF"; now = t + 60))
        @test K.take_revisions!(kb, "RF"; now = t + 130) == ["survey.jl"]
        @test read(joinpath(kept, "survey.jl"), String) == nb("First count")
        @test sort(readdir(kept)) == ["survey.jl"]
        first_rev = only(K.notebook_history(kb, "RF", "survey.jl"))
        @test first_rev.people == ["ada@x.org"] && !first_rev.removed
        @test only(K.query(kb, "SELECT document FROM notebook_revisions")).document == "reef-1"
        @test isempty(K.take_revisions!(kb, "RF"; now = t + 200))               # as kept
        # Changing all the time, it is taken after fifteen minutes.
        t1 = t + 1000
        write(joinpath(dir, "survey.jl"), nb("Second count"))
        @test isempty(K.take_revisions!(kb, "RF"; now = t1))
        write(joinpath(dir, "survey.jl"), nb("Third count"))
        @test isempty(K.take_revisions!(kb, "RF"; now = t1 + 100))
        @test K.take_revisions!(kb, "RF"; now = t1 + 901) == ["survey.jl"]
        third = first(K.notebook_history(kb, "RF", "survey.jl"))
        # No one was in the room since the revision before.
        @test isempty(third.people)
        d = K.revision_diff(kb, "RF", third.id)
        @test occursin("-First count", d) && occursin("+Third count", d)
        @test occursin("+First count", K.revision_diff(kb, "RF", first_rev.id))
        # When its hub stops, what changed is taken at once; any file of the project, not notebooks only.
        write(joinpath(dir, "table.js"), "draw()")
        @test K.take_revisions!(kb, "RF"; now = t1 + 1000, final = true) == ["table.js"]
        # A file taken away is taken away in the content, and listed for restoring.
        rm(joinpath(dir, "survey.jl"))
        @test K.take_revisions!(kb, "RF"; now = t1 + 1100, final = true) == ["survey.jl"]
        @test !isfile(joinpath(kept, "survey.jl")) && only(K.removed_notebooks(kb, "RF")).path == "survey.jl"
        gone = first(K.notebook_history(kb, "RF", "survey.jl"))
        @test gone.removed && gone.hash == ""
        @test_throws Exception K.restore_revision!(kb, K.account_caller(kb, ada, :session), "RF", gone.id)
        # Restored: into the box and the content, a revision of its own naming the one put back.
        new = K.restore_revision!(kb, K.account_caller(kb, ada, :session), "RF", third.id)
        @test read(joinpath(dir, "survey.jl"), String) == nb("Third count") == read(joinpath(kept, "survey.jl"), String)
        latest = first(K.notebook_history(kb, "RF", "survey.jl"))
        @test latest.id == new && latest.restored == third.id && latest.people == ["ada@x.org"]
        @test isempty(K.removed_notebooks(kb, "RF")) && isempty(K.take_revisions!(kb, "RF"; now = t1 + 1200, final = true))
        # A box with nothing in it removes nothing.
        foreach(f -> rm(joinpath(dir, f); force = true), ("survey.jl", "table.js", "leak.jl"))
        @test isempty(K.take_revisions!(kb, "RF"; now = t1 + 1300, final = true)) && isfile(joinpath(kept, "survey.jl"))
        # A box made again starts from the notebooks kept.
        rm(dir; recursive = true)
        K.DOCKER[] = args -> (; ok = true, out = "", err = "")
        K.prepare_box!(slate, "RF"; content = kb.config)
        @test read(joinpath(dir, "survey.jl"), String) == nb("Third count") && read(joinpath(dir, "table.js"), String) == "draw()"
        @test isdir(joinpath(dir, "rooms"))
        # The streams do not carry them, and the site is not built from them.
        @test !any(startswith("projects/"), keys(K.content_files(kb.config)))
        @test !K.streamed_content_path("projects/RF/notebooks/survey.jl") && K.streamed_content_path("pages/projects.md")
        @test !any(n -> startswith(n, "content/projects/"), first.(K.site_source_files(kb.config)))
        # Over the API, for the project's contributors.
        cookie = "kb_session=" * K.start_session!(kb, ada, sh)
        get_(target) = (r = K.respond_service(kb, K.HTTP.Request("GET", target, ["Host" => "kb.example.org", "Cookie" => cookie], ""); shared = true);
                        (r.status, K.JSON.parse(String(r.body))))
        st, h = get_("/api/projects/RF/collab/notebooks/history?path=survey.jl")
        @test st == 200 && [r["id"] for r in h["revisions"]] == [r.id for r in K.notebook_history(kb, "RF", "survey.jl")]
        st, d = get_("/api/projects/RF/collab/notebooks/diff?id=$(third.id)&against=$(first_rev.id)")
        @test st == 200 && occursin("+Third count", d["diff"])
        st, l = get_("/api/projects/RF/collab/notebooks")
        @test st == 200 && l["asleep"] && isempty(l["removed"])
        @test first(get_("/api/projects/RF/collab/notebooks/history?path=../secret")) == 400
    finally
        K.DOCKER[] = K._docker_cli
        K.HUB_ANSWERS[] = K._hub_answers_http
        lock(() -> (empty!(K.REV_PENDING); empty!(K.REV_SEEN)), K.REV_LOCK)
        close(kb)
    end
end

@zset "agents work in a hosted project's notebooks through the knowledge base's tools" begin
    # A stand-in for the WT project's hub: what it was asked, and its answers.
    asked = Any[]
    hub = K.HTTP.serve!("127.0.0.1", 0) do r
        r.target == "/api/hosted/notebooks" && return K.HTTP.Response(200, "{\"notebooks\":[]}")
        b = K.JSON.parse(String(r.body))
        push!(asked, (; secret = K.HTTP.header(r, "X-Zemi-Hub-Secret"), name = K.HTTP.header(r, "X-Zemi-Name"), b))
        b["tool"] == "list" && return K.HTTP.Response(200, K.JSON.json(Dict("notebooks" =>
            [Dict("name" => "survey.jl", "title" => "Reef survey", "people" => ["Bea"])])))
        b["notebook"] == "gone" && return K.HTTP.Response(404, K.JSON.json(Dict("error" => "No notebook gone.jl in this project")))
        K.HTTP.Response(200, K.JSON.json(Dict("notebook" => "survey", "result" => "$(b["tool"]) on $(b["notebook"])")))
    end
    slate = K.SlateConfig(; host = "{project}.slate.kb.example.org", projects = ["WT"],
                          hubs = Dict("WT" => "http://127.0.0.1:$(K.HTTP.port(hub))"), secret = "s3cret")
    kb = open_kb(temp_config(; layers = Layer[], slate))
    saved = K._KB[]
    K._KB[] = kb
    try
        K.create_project!(kb, "Writing together"; key = "WT", by = K.person("Ada"))
        K.create_project!(kb, "Elsewhere"; key = "EL", by = K.person("Ada"))
        @test occursin("survey.jl: Reef survey (open now: Bea)", K.notebooks_tool("WT"))
        @test K.notebook_read("WT", "survey"; cells = "sites") == "read on survey"
        call = last(asked)
        @test call.secret == K.slate_hub_secret(slate, "WT") && call.b["args"] == Dict("cells" => "sites")
        @test startswith(call.name, "Claude for")
        K.notebook_add_cell("WT", "survey", "x = 1"; id = "x", run = false)
        @test last(asked).b["tool"] == "add_cell" && last(asked).b["args"]["id"] == "x" && last(asked).b["args"]["run"] === false
        K.notebook_edit_cell("WT", "survey", "x", "x = 2"); K.notebook_run("WT", "survey", "x")
        @test [a.b["tool"] for a in asked[end-1:end]] == ["edit_cell", "run"]
        # What the hub refuses, and a project whose notebooks are not hosted here.
        @test K.notebook_view("WT", "gone", "x") == "⛔ No notebook gone.jl in this project"
        n = length(asked)
        @test startswith(K.notebook_read("EL", "survey"), "⛔ EL's notebooks are not kept on a hub") && length(asked) == n
        # Over /mcp, to those who change work in projects.
        @test all(t -> K.TOOLS[][findfirst(x -> x.name == t, K.TOOLS[])].need == "tasks.edit",
                  ["notebooks", "notebook_read", "notebook_add_cell", "notebook_edit_cell", "notebook_run", "notebook_view"])
    finally
        K._KB[] = saved
        close(kb)
        close(hub)
    end
end

@zset "a hosted hub's Agent panel runs its agent at the knowledge base, for a contributor, with the notebook tools" begin
    # A stand-in for the project's hub, taking the agent's events.
    events = Channel{Any}(8)
    hub = K.HTTP.serve!("127.0.0.1", 0) do r
        put!(events, (K.HTTP.header(r, "X-Zemi-Hub-Secret"), r.target, K.JSON.parse(String(r.body))))
        K.HTTP.Response(200, "{}")
    end
    sh = shared_config(sign_up = :open, default_role = "Reader")
    slate = K.SlateConfig(; host = "{project}.slate.kb.example.org", projects = ["RF"],
                          hubs = Dict("RF" => "http://127.0.0.1:$(K.HTTP.port(hub))"), secret = "s3cret")
    kb = open_kb(temp_config(; shared = sh, layers = Layer[], slate))
    K.ensure_roles!(kb)
    account(email) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, ["Learner"]); uid)
    ada, cy = account("ada@x.org"), account("cy@x.org")
    K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
    cache = mktempdir()
    called = Any[]
    oldcall = K.AGENT_CALL[]
    K.AGENT_CALL[] = (name, args) -> (push!(called, (name, args));
                                      name == :agent_open ? K.JSON.json(Dict("agent_id" => args["id"])) : "{\"turn\":1}")
    secret = K.slate_hub_secret(slate, "RF")
    ask(tool, args; user = ada, notebook = "survey.jl", with = secret) =
        K.hosted_agent_response(kb, K.HTTP.Request("POST", "/.zemi/agent", ["X-Zemi-Hub-Secret" => with],
            K.JSON.json(Dict("tool" => tool, "args" => args, "user" => string(user), "notebook" => notebook))), "RF")
    reply(r) = K.JSON.parse(K.JSON.parse(String(r.body))["reply"])
    aid = ""
    try
        withenv("XDG_CACHE_HOME" => cache, "KAIMON_CACHE_DIR" => nothing) do
            @test ask("agent_open", Dict("id" => "slate-ab12"); with = "wrong").status == 403
            @test ask("agent_open", Dict("id" => "slate-ab12"); user = cy).status == 403            # not a contributor
            @test ask("agent_open", Dict("id" => "slate-ab12"); notebook = "../x.jl").status == 400
            @test ask("dbg_eval", Dict("agent_id" => "x")).status == 400                            # not an agent tool
            r = ask("agent_open", Dict("id" => "slate-ab12", "model" => ""))
            @test r.status == 200
            aid = reply(r)["agent_id"]
            @test aid == "zemi-hosted-rf-slate-ab12"
        end
        # Opened in a folder of its own, held to the notebook and reading tools, told its notebook,
        # with the default model, and working for Ada.
        _, args = only(c for c in called if first(c) == :agent_open)
        @test args["only"] === true && args["model"] == "sonnet" && occursin("survey.jl", args["system_prompt"])
        @test "mcp__kaimon__zemi_notebook_add_cell" in args["allowed_tools"] && !any(t -> occursin("ingest", t), args["allowed_tools"])
        @test K.AGENT_CALLERS[aid].user_id == ada
        # Its other calls pass through, for the hub of its project.
        @test reply(ask("agent_send", Dict("agent_id" => aid, "text" => "Plot the sites"))) == Dict("turn" => 1)
        @test last(called) == (:agent_send, Dict("agent_id" => aid, "text" => "Plot the sites"))
        @test ask("agent_send", Dict("agent_id" => aid, "text" => "x"); user = cy).status == 403
        @test ask("agent_status", Dict("agent_id" => "zemi-hosted-ot-slate-1")).status == 404
        # Its events, as Kaimon logs them, go to the hub.
        mkpath(joinpath(cache, "kaimon", "agents"))
        open(joinpath(cache, "kaimon", "agents", "$aid.events.jsonl"), "a") do io
            println(io, K.JSON.json(Dict("ts" => 1.0, "kind" => "assistant_text", "turn" => 1, "data" => Dict("text" => "Plotted."))))
        end
        @test timedwait(() -> isready(events), 10.0) == :ok
        s, target, b = take!(events)
        @test s == secret && target == "/api/hosted/agent-events" && b["agent_id"] == aid && b["events"][1]["data"]["text"] == "Plotted."
        # Closed, it is forgotten.
        ask("agent_close", Dict("agent_id" => aid))
        @test !haskey(K.HOSTED_AGENTS, aid) && !haskey(K.AGENT_CALLERS, aid)
    finally
        K.AGENT_CALL[] = oldcall
        isempty(aid) || K.forget_hosted_agent!(aid)
        close(kb)
        close(hub)
    end
end
