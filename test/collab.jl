# Notebooks written together: rooms, chat, who is working where, and the hubs the knowledge base hosts.
# Each testset is a statement of the file (see runtests.jl).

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

@zset "a room keeps the repository its notebook is in, for those it admits, and only a published one" begin
    sh = shared_config(sign_up = :open, default_role = "Reader")
    kb = open_kb(temp_config(; shared = sh, layers = Layer[], slate = K.SlateConfig(shared = true)))
    K.ensure_roles!(kb)
    account(email) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, ["Learner"]); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    ada, bea, cy = account("ada@x.org"), account("bea@x.org"), account("cy@x.org")
    K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
    foreach(u -> K.set_member!(kb, "RF", u, "contributor"), (bea, cy))
    commit = "0123456789abcdef0123456789abcdef01234567"
    src(; kw...) = Dict{String,Any}("remote" => "https://github.com/reefs/survey.git", "commit" => commit,
                                    "path" => "notebooks/survey.jl", "changed" => ["src/Reefs.jl"],
                                    (String(k) => v for (k, v) in kw)...)

    r = K.room_notebook!(kb, as(ada), "RF", "doc-1"; title = "Survey", hub = "own", source = src())
    @test r.source == src()
    # A card without a source leaves the room's as it was; the ticket says it.
    @test K.room_notebook!(kb, as(bea), "RF", "doc-1"; title = "Survey", hub = "own").source["commit"] == commit
    @test K.room_source(kb, "RF/doc-1")["path"] == "notebooks/survey.jl"
    # Only an address another machine fetches from, a full commit and a path inside the repository.
    for bad in (src(remote = "/Users/ada/reefs"), src(remote = "file:///srv/reefs.git"), src(commit = "0123abc"),
                src(path = "../elsewhere.jl"), src(path = "/etc/passwd"))
        @test K.room_source(bad) === nothing
        @test K.room_notebook!(kb, as(bea), "RF", "doc-1"; title = "Survey", source = bad).source["commit"] == commit
    end
    @test K.room_source(src(remote = "git@github.com:reefs/survey.git", changed = ["a.jl", "../b.jl"]))["changed"] == ["a.jl"]
    # A newer commit from anyone in the room replaces it.
    newer = "fedcba9876543210fedcba9876543210fedcba98"
    @test K.room_notebook!(kb, as(bea), "RF", "doc-1"; title = "Survey", source = src(commit = newer, changed = String[])).source["commit"] == newer
    # Shared with Bea alone: Cy neither reads nor changes it.
    K.set_room_members!(kb, as(ada), "RF", "doc-1", [bea])
    r = K.room_notebook!(kb, as(cy), "RF", "doc-1"; title = "Survey", source = src())
    @test r.source === nothing && K.room_source(kb, "RF/doc-1")["commit"] == newer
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
    people, busy, steps = Ref(String[]), Ref(false), Symbol[]
    ok = (; ok = true, out = "", err = "")
    K.DOCKER[] = function (args)
        push!(calls, args)
        push!(steps, K.hub_step("RF").step)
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
        @test calls[6][2] == "-d" && K.hub_image(hc) in calls[6] && steps[3] == :image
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
        empty!(calls); empty!(steps)
        wait(K.start_hub!(kb, "RF"))
        @test [c[1] for c in calls] == ["image", "inspect", "start"] && K.hub_state("RF").state == :up
        # The image built, a start does not show building it.
        @test !(:image in steps)
        # A container made from another image is made again from the one run now.
        made[] = "julia:1.13"; empty!(calls)
        wait(K.start_hub!(kb, "RF"))
        @test [c[1] for c in calls] == ["image", "inspect", "rm", "run"] && made[] == K.hub_image(hc)
        @test check("text/html").status == 200
        # Asleep, joining a room whose notebook the hosted hub keeps, from one's own hub, starts it: the room
        # holds no copy. A room of a notebook on a person's own hub does not, nor does the hosted hub itself.
        ada_c = K.session_caller(kb, K.start_session!(kb, ada, sh))
        K.room_notebook!(kb, ada_c, "RF", "doc-h"; title = "Survey", hub = "hosted")
        K.room_notebook!(kb, ada_c, "RF", "doc-o"; title = "Draft", hub = "own")
        status[] = "exited"; up[] = false; K._hub_state!("RF", :stopped)
        lock(() -> empty!(K.HUB_UP), K.HUB_LOCK)
        @test !K.wake_room_hub!(kb, ada_c, "RF", "doc-o") && !K.wake_room_hub!(kb, ada_c, "RF", "doc-none")
        hub_c = K.Caller(nothing, "RF server", "", Set(["read"]), :hosted_hub, nothing, Set(["RF"]))
        @test !K.wake_room_hub!(kb, hub_c, "RF", "doc-h") && K.hub_state("RF").state == :stopped
        @test K.wake_room_hub!(kb, ada_c, "RF", "doc-h")
        @test timedwait(() -> K.hub_state("RF").state == :up, 10.0) == :ok
        lock(() -> empty!(K.HUB_UP), K.HUB_LOCK)
        @test !K.wake_room_hub!(kb, ada_c, "RF", "doc-h")                   # up: nothing to start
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
    # It takes requests for its host, and for its Service's name, by which the knowledge base asks it.
    @test env["KAIMONSLATE_ALLOWED_HOSTS"] == "rf.slate.kb.example.org,zemi-slate-rf"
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

"Forget the hub tools a test served."
reset_hub_tools!() = lock(K.HUB_TOOLS_LOCK) do
    K.HUB_TOOLS[] = Dict{String,K.HubTool}()
    K.HUB_CATALOGS["slate"] = Any[]
    K.HUB_CATALOGS["notebooks"] = Dict{String,Any}()
end

@zset "agents work in a hosted project's notebooks through the tools its hub runs" begin
    # A stand-in for the WT project's hub: its catalog of tools, what it was asked, and its answers.
    schema(props...; required = String[]) = Dict("type" => "object", "properties" => Dict(props...), "required" => required)
    catalog = Dict(
        "tools" => [Dict("name" => "read", "description" => "Read a notebook.",
                         "schema" => schema("notebook" => Dict("type" => "string"), "cells" => Dict("type" => "string"); required = ["notebook"])),
                    Dict("name" => "api", "description" => "Slate's helpers.", "schema" => schema("topic" => Dict("type" => "string"))),
                    Dict("name" => "spec_ask", "description" => "Ask the person.", "schema" => schema("question" => Dict("type" => "string")))],
        "notebook_tools" => [
            Dict("name" => "fib_table", "notebook" => "survey.jl", "access" => "view", "cell" => "tool",
                 "description" => "    fib_table(n::Int) -> String\n\nThe first `n` numbers.", "schema" => schema("n" => Dict("type" => "integer"); required = ["n"])),
            Dict("name" => "count", "notebook" => "a.jl", "access" => "contribute", "description" => "", "schema" => schema()),
            Dict("name" => "count", "notebook" => "b.jl", "access" => "contribute", "description" => "", "schema" => schema())])
    asked = Any[]
    hub = K.HTTP.serve!("127.0.0.1", 0) do r
        r.target == "/api/hosted/notebooks" && return K.HTTP.Response(200, "{\"notebooks\":[]}")
        if r.target == "/api/hosted/tools"
            K.HTTP.header(r, "X-Zemi-Hub-Secret") == K.slate_hub_secret(slate, "WT") || return K.HTTP.Response(403, "{}")
            return K.HTTP.Response(200, K.JSON.json(catalog))
        end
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
        # The hub's catalog: Slate's tools, taking the project, and the notebooks' own, named for the
        # project (and for their notebook when two share a name), served to those who reach it so far.
        @test K.refresh_hub_tools!(kb, "WT") && !K.refresh_hub_tools!(kb, "EL")
        tools = K.HUB_TOOLS[]
        @test Set(keys(tools)) == Set(["slate_read", "slate_api", "slate_spec_ask", "wt_fib_table", "wt_a_count", "wt_b_count"])
        @test Set(tools["slate_read"].schema["required"]) == Set(["project", "notebook"]) &&
              haskey(tools["slate_read"].schema["properties"], "project")
        @test tools["wt_fib_table"].level == K.VIEW && tools["wt_a_count"].level == K.CONTRIBUTE
        @test tools["wt_fib_table"].schema["required"] == ["n"] && occursin("survey.jl", tools["wt_fib_table"].description)
        # Slate's tools run on the named project's hub, for the person the agent works for.
        @test K.call_hub_tool(tools["slate_read"], Dict("project" => "WT", "notebook" => "survey", "cells" => "sites")) == "read on survey"
        call = last(asked)
        @test call.secret == K.slate_hub_secret(slate, "WT") && call.b["args"] == Dict("cells" => "sites") && call.b["declared"] === false
        @test startswith(call.name, "Claude for")
        @test K.call_hub_tool(tools["slate_api"], Dict("project" => "WT", "topic" => "echart")) == "api on "
        @test startswith(K.call_hub_tool(tools["slate_api"], Dict("topic" => "echart")), "⛔ Name the project")
        # A notebook's tool runs in its notebook.
        @test K.call_hub_tool(tools["wt_fib_table"], Dict("n" => 8)) == "fib_table on survey.jl"
        @test last(asked).b["declared"] === true && last(asked).b["args"] == Dict("n" => 8)
        # What the hub refuses, and a project whose notebooks are not hosted here.
        @test K.call_hub_tool(tools["slate_read"], Dict("project" => "WT", "notebook" => "gone")) == "⛔ No notebook gone.jl in this project"
        n = length(asked)
        @test startswith(K.call_hub_tool(tools["slate_read"], Dict("project" => "EL", "notebook" => "survey")),
                         "⛔ EL's notebooks are not kept on a hub") && length(asked) == n
        # The catalogs are kept, and served again from there.
        reset_hub_tools!()
        @test Set(t.name for t in K.load_hub_tools!(kb)) == Set(keys(tools))
        # An agent in one of the project's notebooks has them, and is told of the notebooks' own.
        K.serve_hub_tools!(K.load_hub_tools!(kb))
        allowed = K.hosted_agent_tools("WT")
        @test "mcp__kaimon__zemi_slate_read" in allowed && "mcp__kaimon__zemi_wt_fib_table" in allowed &&
              "mcp__kaimon__zemi_notebooks" in allowed && "mcp__kaimon__zemi_search" in allowed
        @test !any(t -> occursin("ingest", t), allowed)
        prompt = K.hosted_agent_system("WT", "survey.jl")
        @test occursin("`wt_fib_table` (survey.jl): The first `n` numbers.", prompt) && !occursin("fib_table(n::Int)", prompt)
        @test occursin("ask them with `slate_spec_ask`", prompt)
        # A hub tool that takes long, a question waiting for its person, says it is still waiting,
        # and what the call threw is thrown.
        said = Int[]
        @test K.await_saying(s -> push!(said, s), @async((sleep(0.35); 7)), 0.1) == 7 && length(said) >= 2
        @test_throws ErrorException K.await_saying(s -> nothing, @async(error("refused")), 0.1)
        @test !occursin("offer these tools", K.hosted_agent_system("EL", "x.jl"))
    finally
        reset_hub_tools!()
        K._KB[] = saved
        close(kb)
        close(hub)
    end
end

@zset "the hub tools are offered over /mcp to the people of their project" begin
    sh = shared_config(sign_up = :open, default_role = "Reader")
    slate = K.SlateConfig(; host = "{project}.slate.kb.example.org", projects = ["RF"], hubs = Dict("RF" => "http://127.0.0.1:1"), secret = "s")
    kb = open_kb(temp_config(; shared = sh, layers = Layer[], slate))
    saved = K._KB[]
    K._KB[] = kb
    try
        K.ensure_roles!(kb)
        account(email) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, ["Learner"]); uid)
        ada, cy, bo = account("ada@x.org"), account("cy@x.org"), account("bo@x.org")
        K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
        K.set_member!(kb, "RF", bo, "viewer")
        lock(K.HUB_TOOLS_LOCK) do
            K.HUB_CATALOGS["notebooks"]["RF"] = [
                Dict("name" => "look", "notebook" => "s.jl", "access" => "view", "schema" => Dict("type" => "object", "properties" => Dict())),
                Dict("name" => "change", "notebook" => "s.jl", "access" => "contribute", "schema" => Dict("type" => "object", "properties" => Dict()))]
        end
        K.serve_hub_tools!(K.hub_tools(K.HUB_CATALOGS))
        seen(uid) = filter(t -> startswith(t, "zemi.rf_"), K.mcp_tools(K.account_caller(kb, uid, :session)))
        @test seen(ada) == ["zemi.rf_change", "zemi.rf_look"]
        @test seen(bo) == ["zemi.rf_look"]
        @test isempty(seen(cy))
    finally
        reset_hub_tools!()
        K._KB[] = saved
        close(kb)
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
    agent_log(id) = joinpath(cache, "kaimon", "agents", "$id.events.jsonl")
    # Opening an agent starts its event log afresh, as Kaimon does.
    K.AGENT_CALL[] = (name, args) -> (push!(called, (name, args));
                                      name == :agent_open ? (isfile(agent_log(args["id"])) && write(agent_log(args["id"]), "");
                                                             K.JSON.json(Dict("agent_id" => args["id"]))) : "{\"turn\":1}")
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
            # The log an earlier agent of the notebook left, longer than the new agent's first events.
            mkpath(dirname(agent_log("zemi-hosted-rf-slate-ab12")))
            write(agent_log("zemi-hosted-rf-slate-ab12"),
                  join((K.JSON.json(Dict("kind" => "assistant_text", "turn" => i, "data" => Dict("text" => "earlier"))) * "\n" for i in 1:50)))
            r = ask("agent_open", Dict("id" => "slate-ab12", "model" => ""))
            @test r.status == 200
            aid = reply(r)["agent_id"]
            @test aid == "zemi-hosted-rf-slate-ab12"
        end
        # Opened in a folder of its own, held to the notebook and reading tools, told its notebook,
        # with the default model, and working for Ada.
        _, args = only(c for c in called if first(c) == :agent_open)
        @test args["only"] === true && args["model"] == "sonnet" && occursin("survey.jl", args["system_prompt"])
        @test "mcp__kaimon__zemi_notebooks" in args["allowed_tools"] && !any(t -> occursin("ingest", t), args["allowed_tools"])
        @test K.AGENT_CALLERS[aid].user_id == ada
        # Its other calls pass through, for the hub of its project.
        @test reply(ask("agent_send", Dict("agent_id" => aid, "text" => "Plot the sites"))) == Dict("turn" => 1)
        @test last(called) == (:agent_send, Dict("agent_id" => aid, "text" => "Plot the sites"))
        @test ask("agent_send", Dict("agent_id" => aid, "text" => "x"); user = cy).status == 403
        @test ask("agent_status", Dict("agent_id" => "zemi-hosted-ot-slate-1")).status == 404
        # Its events, as Kaimon logs them, go to the hub, from the first.
        open(agent_log(aid), "a") do io
            println(io, K.JSON.json(Dict("ts" => 1.0, "kind" => "assistant_text", "turn" => 1, "data" => Dict("text" => "Plotted."))))
        end
        @test timedwait(() -> isready(events), 10.0) == :ok
        if isready(events)
            s, target, b = take!(events)
            @test s == secret && target == "/api/hosted/agent-events" && b["agent_id"] == aid && b["events"][1]["data"]["text"] == "Plotted."
        end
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
