# The shared service: accounts, roles, signing in, access to projects and documents, administration and the public pages.
# Each testset is a statement of the file (see runtests.jl).

@zset "whoever runs a knowledge base for themselves has an account" begin
    kb = open_kb(temp_config(layers = Layer[]))
    try
        me = K.person("Rowan")
        # Work they were given by name before they had an account, and a project they did not join.
        K.create_project!(kb, "Before"; key = "BE", by = me)
        t = K.create_task!(kb, "BE", "Read the survey"; by = me)
        foreach(sql -> K.execute!(kb, sql), ("DELETE FROM users", "DELETE FROM kv WHERE key = 'owner'"))   # as before accounts
        K.execute!(kb, "UPDATE tasks SET assignee = 'Rowan' WHERE id = ?", (K.task_ref(kb, t),))
        # A note of their vault read then, for no one: open to whoever manages documents.
        n, _ = K.put_record!(kb, "obsidian", (; key = "people/local/Notes/Diary.md", title = "Diary", date = "2026-11-01",
                                              sections = [(heading = "Diary", text = "Mine.")]); read = false)
        @test K.scalar(kb, "SELECT access FROM papers WHERE doc_id = ?", (n,)) == "projects"
        # Asked for, the account is made: theirs by the name and email git (here, the tests) gives.
        o = K.owner(kb)
        @test (o.name, o.email) == ("Rowan", "rowan@example.org") && K.owner(kb) == o                 # made once
        @test "Admin" in [String(r.role) for r in K.query(kb, "SELECT role FROM user_roles WHERE user_id = ?", (o.id,))]
        c = K.local_caller(kb)
        @test c.user_id == o.id && c.via == :local && K.person_id(c) == "rowan@example.org" && K.caller_name(c) == "Rowan"
        # The work is theirs by account, they belong to every project, and agents may ask them.
        @test K.task(kb, t).assignee == "rowan@example.org"
        @test K.in_project(kb, o.id, "BE") && any(p -> p.id == "rowan@example.org", K.people(kb; project = "BE"))
        q = K.question_recipient(kb, t, K.agent("Claude for Rowan"), "Rowan")
        @test q == ("person", "rowan@example.org")
        K.create_project!(kb, "After"; key = "AF", owner = c.user_id, by = me)
        @test K.in_project(kb, o.id, "AF")
        # Their vault's note is theirs alone from then on.
        @test K.document_holders(kb, n) == [o.id] && K.scalar(kb, "SELECT access FROM papers WHERE doc_id = ?", (n,)) == "private"
        # In a shared service no one runs it for themselves: the local caller is the service's own. Their note is
        # still theirs alone, hidden from an admin too.
        K.SHARED_MODE[] = true
        @test K.owner(kb) === nothing && K.local_caller(kb).user_id === nothing
        admin = K.Caller(o.id + 1, "Bea", "bea@example.org", Set(K.PERMISSION_NAMES), :session, nothing)
        @test !K.document_visible(kb, admin, n) && n in K.unfound_documents(kb, admin)
        @test K.document_visible(kb, K.Caller(o.id, o.name, o.email, Set(["read"]), :session, nothing), n)
    finally
        K.SHARED_MODE[] = false
        close(kb)
    end
end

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
