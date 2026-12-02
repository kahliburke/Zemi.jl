# Running it on a machine: the store, threads and jobs, processes, installing, Kaimon, zemi dev and zemi connect.
# Each testset is a statement of the file (see runtests.jl).

@zset "store" begin
    @test K.in_marks(3) == "?, ?, ?" && K.in_marks(1) == "?"
    kb = open_kb(temp_config())
    @test add_papers!(kb, ["https://arxiv.org/abs/2609.00001v2", "2609.00002", "2609.00001"]) == ["2609.00001", "2609.00002"]
    @test scalar(kb, "SELECT count(*) FROM papers") == 2
    K.migrate!(kb)  # idempotent
    @test scalar(kb, "SELECT value FROM kv WHERE key = 'schema_version'") == string(K.schema_version())
    @test_throws ErrorException add_papers!(kb, ["nonsense"])
    # A paper with no stored vector has no related papers, and Qdrant is not asked for one.
    @test K.related_papers(kb, "2609.00001") == []
    close(kb)
end

@zset "reading connections" begin
    @test K.reads_only("SELECT 1") && K.reads_only("  with x AS (SELECT 1) SELECT * FROM x")
    @test !K.reads_only("WITH x AS (SELECT 1) DELETE FROM papers") && !K.reads_only("INSERT INTO kv VALUES ('a', 'b')")
    @test !K.reads_only("PRAGMA user_version")
    kb = open_kb(temp_config())
    add_papers!(kb, ["2609.00001"])
    # A transaction's own reads see what it wrote; others, on connections of their own, see the
    # database as last committed, without waiting for the transaction to end.
    seen_inside = seen_outside = -1
    K.transaction(kb) do
        K.execute!(kb, "INSERT INTO kv VALUES ('reading', 'yes')")
        seen_inside = scalar(kb, "SELECT count(*) FROM kv WHERE key = 'reading'")
        seen_outside = fetch(Threads.@spawn scalar(kb, "SELECT count(*) FROM kv WHERE key = 'reading'"))
    end
    @test seen_inside == 1 && seen_outside == 0
    @test scalar(kb, "SELECT count(*) FROM kv WHERE key = 'reading'") == 1
    @test 1 <= kb.opened[] <= K.max_readers()
    # A reading connection refuses to write.
    db = take!(kb.readers)
    @test_throws K.SQLite.SQLiteException K.DBInterface.execute(db, "DELETE FROM kv")
    put!(kb.readers, db)
    # Many reads at once share at most max_readers connections.
    @test all(==(1), fetch.([Threads.@spawn scalar(kb, "SELECT count(*) FROM papers") for _ in 1:50]))
    @test kb.opened[] <= K.max_readers()
    close(kb)
    # Read once closed, with every connection it may open counted, it says so rather than wait.
    kb.opened[] = K.max_readers()
    @test !isopen(kb) && fetch(Threads.@spawn try scalar(kb, "SELECT 1") catch e e end) isa ErrorException
    # A database in memory is read on its one connection.
    mem = K.KB(Config(; data_dir = mktempdir()), K.SQLite.DB(), ReentrantLock())
    @test scalar(mem, "SELECT 2") == 2 && mem.opened[] == 0
end

@zset "version checks" begin
    # A quarter of the time since the latest version, between a week and half a year.
    now = K.DateTime(2026, 10, 1)
    due(latest, checked) = K.version_check_due(latest, checked; now)
    @test !due("2026-09-20", "2026-09-28T00:00:00Z") && due("2026-09-20", "2026-09-23T00:00:00Z")   # new: weekly
    @test !due("2025-10-01", "2026-08-01T00:00:00Z") && due("2025-10-01", "2026-06-01T00:00:00Z")   # a year: quarterly
    @test !due("2020-01-01", "2026-05-01T00:00:00Z") && due("2020-01-01", "2026-03-01T00:00:00Z")   # old: half-yearly
    @test due("2020-01-01", missing) && due(missing, "2026-01-01T00:00:00Z")
end

@zset "what this machine can run" begin
    saved_agents, saved_qdrant = K.AGENTS_AVAILABLE[], qdrant_state()
    try
        K.AGENTS_AVAILABLE[] = () -> false
        layers = [Layer(; name = "paper-summary-t", model = "qwen3-embedding:4b", unit = :paper, source = "opus-agent-pdf"),
                  Layer(; name = "hosted-t", model = "m", unit = :chunk, url = "https://example.com/v1", key = "env:ZEMI_NO_SUCH_KEY")]
        kb = open_kb(temp_config(; layers, mutool = "no-such-mutool", ollama_url = "http://127.0.0.1:1", qdrant_url = "http://127.0.0.1:1",
                                 summarizer = "opus-agent-pdf", code_summarizer = "opus-agent-code"))
        gone = K.unavailable(kb; fresh = true)
        @test Set(keys(gone)) == Set([:parser, :embedder, :qdrant, :summarizer, :code_summarizer, :record_summarizer])
        @test occursin("no-such-mutool", gone[:parser]) && occursin("opus-agent-code", gone[:code_summarizer])
        @test occursin("Ollama is not running", gone[:embedder]) && occursin("ZEMI_NO_SUCH_KEY", gone[:embedder])
        # While the service starts Qdrant and its Kaimon, they are said to be starting. Once it has
        # started, that check is given once more while a new one is made, without waiting on it.
        K.STARTING[] = true
        starting = K.unavailable(kb; fresh = true)
        @test starting[:qdrant] == "Qdrant is starting" && occursin("Kaimon is starting", starting[:summarizer])
        @test K.UNAVAILABLE[].starting && !K.services_stale(K.UNAVAILABLE[])
        K.STARTING[] = false
        @test K.services_stale(K.UNAVAILABLE[]) && K.unavailable(kb)[:qdrant] == "Qdrant is starting"
        @test timedwait(() -> !K.UNAVAILABLE[].starting, 30) == :ok
        @test occursin("not answering", K.unavailable(kb)[:qdrant])
        # A check half a minute old is given, and replaced in the background.
        K.UNAVAILABLE[] = (; at = time() - 60, out = Dict(:qdrant => "an old answer"), starting = false)
        @test K.unavailable(kb) == Dict(:qdrant => "an old answer")
        @test timedwait(() -> K.UNAVAILABLE[].at > time() - 30, 30) == :ok && occursin("not answering", K.unavailable(kb)[:qdrant])
        # A codebase is read from its files, so it needs no PDF parser; removing needs nothing.
        @test K.action_needs(kb.config, "ingest") == [:parser, :embedder, :qdrant, :summarizer]
        @test K.action_needs(kb.config, "ingest"; kind = K.CODEBASE) == [:embedder, :qdrant, :code_summarizer]
        @test K.action_needs(kb.config, "classify"; kind = K.CODEBASE) == [:summarizer]
        @test isempty(K.action_needs(kb.config, "drop"))
        @test isempty(K.action_needs(temp_config(; layers = Layer[]), "ingest"; kind = K.CODEBASE))
        add_papers!(kb, ["2609.00001"])
        @test isempty(K.cannot_run(kb, "refresh", ["2609.00001"]))
        e = try K.start_action(kb, "ingest", ["2609.00001"]); nothing catch e; e end
        @test e isa ErrorException && startswith(e.msg, "Can't ingest here: MuPDF")
        # Documents are still listed, but none are added where they cannot be read.
        request(method, target, body = UInt8[]) = K.respond_local(kb, K.HTTP.Request(method, target,
            ["X-Zemi" => "1", "Content-Type" => "application/json"], body)).status
        @test request("GET", "/api/documents?q=2609.00001") == 200
        @test request("POST", "/api/documents", K.JSON.json(Dict("arxiv" => "2609.00002"))) == 400
        cannot = K.status_json(kb)["cannot"]
        @test length(cannot["ingest"]["paper"]) == 4 && isempty(cannot["drop"]["paper"])
        # Sync leaves what it cannot read for a machine that can, and says so.
        r = sync!(kb; arxiv = false, classify = false, plan = filter(t -> t.action == :ingest, sync_plan(kb; unread = true)))
        @test isempty(r.ingested) && first(only(r.failed)) == "reading 1 document(s)"
        close(kb)
    finally
        K.AGENTS_AVAILABLE[] = saved_agents
        restore_qdrant!(saved_qdrant)
        K.UNAVAILABLE[] = (; at = 0.0, out = Dict{Symbol,String}(), starting = false)
        K.STARTING[] = false
    end
end

@zset "state threads share" begin
    d = K.LockedDict{Int,Int}()
    computed = Threads.Atomic{Int}(0)
    # Many threads at once: each key's first value is kept, whichever computed it.
    @sync for i in 1:200
        Threads.@spawn get!(() -> (Threads.atomic_add!(computed, 1); i), d, i % 10)
    end
    @test length(d) == 10 && computed[] >= 10 && all(k -> get(d, k, -1) % 10 == k, 0:9)
    d[3] = 42
    @test get!(() -> error("not computed again"), d, 3) == 42
    delete!(d, 3)
    @test !haskey(d, 3) && get(d, 3, nothing) === nothing
end

@zset "background loops" begin
    # Work done on a period goes on past a failure, and ends once the process is stopping, without
    # waiting out its period.
    runs = Threads.Atomic{Int}(0)
    t = K.every!("Counting"; seconds = 0.05) do
        Threads.atomic_add!(runs, 1) == 1 && error("one failure")
    end
    try
        timedwait(() -> runs[] >= 4, 10) == :ok || error("the loop stopped running")
        @test runs[] >= 4
        K.STOPPING[] = true
        @test timedwait(() -> istaskdone(t), 10) == :ok
        t0 = time()
        K.pause(60)
        @test time() - t0 < 1
    finally
        K.STOPPING[] = false
    end
end

@zset "jobs" begin
    # A job touches its stamp when it ends, whether it succeeds or fails.
    waitfor(job) = (timedwait(() -> job.finished !== nothing, 10); job)
    ok, bad = tempname(), tempname()
    @test waitfor(K.start_job(j -> 1, "ok"; changes = ok)).status == :done && isfile(ok)
    @test waitfor(K.start_job(j -> error("no"), "bad"; changes = bad)).status == :failed && isfile(bad)
    @test K.changes_stamp(Config(; data_dir = "/d")) == "/d/changed"
    # A job's report is shown whatever it returns.
    report = waitfor(K.start_job(j -> "Everything was up to date.", "sync"))
    @test endswith(K.format_job(report; detail = true), "Everything was up to date.")
    # A job over documents says how many failed, and fails if every one did.
    some = waitfor(K.start_job(j -> [(; id = "a", ok = true), (; id = "b", ok = false, error = "timed out")], "ingest"))
    # Waiting on a job returns once it has ended.
    gate = Base.Event()
    slow = K.start_job(j -> (wait(gate); 7), "slow")
    @test slow.finished === nothing
    notify(gate)
    @test wait(slow).result == 7 && slow.finished !== nothing
    # When it started and finished, in UTC, as the pages are told it.
    shown = K.job_json(slow)
    @test endswith(shown["started"], "Z") && shown["started"] <= shown["finished"] && abs(K.parse_iso(shown["finished"]) - K.Dates.now(K.Dates.UTC)) < K.Dates.Minute(1)
    # A finished job is kept for a day, for whoever follows it, then forgotten.
    lock(K.JOBS_LOCK) do
        K.forget_old_jobs!(slow.finished + K.JOB_KEEP - K.Dates.Minute(1))
        @test haskey(K.JOBS, slow.id)
        K.forget_old_jobs!(slow.finished + K.JOB_KEEP + K.Dates.Minute(1))
        @test !haskey(K.JOBS, slow.id)
    end
    # The site's files' tags: of files gone (an old build's), dropped as the table fills.
    f = tempname(); write(f, "page")
    lock(() -> foreach(i -> K.ETAGS["/gone/$i"] = (0.0, "x"), 1:K.ETAGS_MAX), K.ETAGS_LOCK)
    tag = K.file_etag(f)
    @test K.file_etag(f) == tag && haskey(K.ETAGS, f) && !haskey(K.ETAGS, "/gone/1")
    @test some.status == :done && some.message == "1 of 2 failed: timed out"
    all_ = waitfor(K.start_job(j -> [(; id = "b", ok = false, error = "timed out")], "ingest"))
    @test all_.status == :failed && all_.error == "b: timed out"
end

@zset "hosted by Kaimon" begin
    HTTP, Sockets = K.HTTP, K.Sockets
    free_port(from) = ((p, s) = Sockets.listenany(Sockets.IPv4("127.0.0.1"), from); close(s); Int(p))
    dir = mktempdir()
    first_port = free_port(20000)
    second_port = free_port(first_port + 1)
    write(joinpath(dir, "config.toml"), "data_dir = \"$dir/data\"\ncollection_prefix = \"zemi_test\"\n[service]\nport = $first_port\n")
    @test K.load_config(joinpath(dir, "config.toml")).service == K.ServiceConfig(; port = first_port)
    @test_throws ErrorException K.service_config(Dict("mode" => "everyone"))
    was = (get(ENV, "ZEMI_CONFIG", nothing), get(ENV, "KAIMON_EXTENSION", nothing), K.HOST_BUILD[])
    serving(port) = try HTTP.get("http://127.0.0.1:$port/api/status"; status_exception = false, readtimeout = 120).status == 401 catch; false end
    try
        K.shutdown()
        ENV["ZEMI_CONFIG"] = joinpath(dir, "config.toml"); ENV["KAIMON_EXTENSION"] = "zemi"
        K.HOST_BUILD[] = (out, log) -> (mkpath(joinpath(out, "1")); write(joinpath(out, "1", "index.html"), "<p>built</p>"))
        @test K.hosted()
        # Hosted, the knowledge base serves on [service] port, for one person (its key asked for).
        wait(K.host!())
        @test K.HOST_STATE[] == "running" && K.HOST[].url == "http://localhost:$first_port" && serving(first_port)
        # The panel's settings are checked before they are written, then apply when it restarts.
        @test_throws ErrorException K.set_machine_setting!("service.mode", "everyone")
        @test_throws ErrorException K.set_machine_setting!("service.port", "eighty")
        @test_throws ErrorException K.set_machine_setting!("judge", "x")
        @test K.set_machine_setting!("service.port", string(second_port)).service.port == second_port
        @test K.HOST[].url == "http://localhost:$first_port"
        wait(K.restart!())
        @test serving(second_port) && !serving(first_port)
        st = K.hosted_status()
        @test st["state"] == "running" && st["url"] == "http://localhost:$second_port"
        @test Dict(s["key"] => s["value"] for s in st["settings"])["service.port"] == second_port
        # Stopping it ends its loops and frees its port.
        K.stop_hosting()
        @test K.HOST_STATE[] == "stopped" && !serving(second_port)
    finally
        K.stop_hosting()
        for (k, v) in zip(("ZEMI_CONFIG", "KAIMON_EXTENSION"), was[1:2])
            v === nothing ? delete!(ENV, k) : (ENV[k] = v)
        end
        K.HOST_BUILD[] = was[3]
        K.STOPPING[] = false
    end
end

@zset "joining the Kaimon installed here" begin
    JSON = K.JSON
    dir = mktempdir()
    kdir, cdir = joinpath(dir, "kaimon"), joinpath(dir, "cache")
    # Copies of Zemi as Pkg installs them, one for each version, and a checkout.
    copy(at) = (mkpath(at); write(joinpath(at, "Project.toml"), "name = \"Zemi\"\n"); at)
    v1, v2 = copy(joinpath(dir, "depot", "packages", "Zemi", "AbCd1")), copy(joinpath(dir, "depot", "packages", "Zemi", "EfGh2"))
    checkout = copy(joinpath(dir, "devel", "Zemi.jl"))
    entries() = JSON.parsefile(joinpath(kdir, "extensions.json"))["extensions"]
    withenv("KAIMON_CONFIG_DIR" => kdir, "KAIMON_CACHE_DIR" => cdir) do
        @test K.register_extension(; project_path = v1) == :no_kaimon && !K.kaimon_runs_zemi()
        mkpath(kdir)
        write(joinpath(kdir, "extensions.json"), JSON.json(Dict("extensions" => [Dict("project_path" => "/elsewhere/Other", "enabled" => true, "auto_start" => true)])))
        @test K.register_extension(; project_path = v1) == :added
        @test length(entries()) == 2 && K.zemi_extension()["project_path"] == v1 && K.kaimon_runs_zemi()
        # Kaimon runs the default config's knowledge base; one `ZEMI_CONFIG` names elsewhere is served here.
        quiet(f) = redirect_stdout(() -> redirect_stderr(f, devnull), devnull)
        @test withenv(() -> quiet(() -> K.kaimon_serves(String[])), "ZEMI_CONFIG" => nothing)
        @test !withenv(() -> K.kaimon_serves(String[]), "ZEMI_CONFIG" => joinpath(dir, "trial", "config.toml"))
        @test K.register_extension(; project_path = v1) == :already
        # An update moves the install: its entry is repointed, keeping whether it starts with Kaimon.
        es = entries(); es[2]["auto_start"] = false
        write(joinpath(kdir, "extensions.json"), JSON.json(Dict("extensions" => es)))
        @test K.register_extension(; project_path = v2) == :repointed
        @test K.zemi_extension()["project_path"] == v2 && K.zemi_extension()["auto_start"] == false && !K.kaimon_runs_zemi()
        @test any(e -> e["project_path"] == "/elsewhere/Other", entries())                  # the others kept
        # A checkout registered is another copy, left as it is unless forced.
        @test K.register_extension(; project_path = checkout, force = true) == :repointed
        @test K.register_extension(; project_path = v2) == :other && K.zemi_extension()["project_path"] == checkout
        @test !K.stale_entry(checkout, v2) && K.stale_entry(v1, v2) && K.stale_entry(joinpath(dir, "gone"), v2)
        write(joinpath(kdir, "extensions.json"), "{ not json")
        @test_throws "does not parse" K.register_extension(; project_path = v1)
        # Kaimon's Qdrant, from the record it keeps of itself while its process lives.
        @test K.kaimon_qdrant() === nothing
        # With no Qdrant of its own, a knowledge base uses Kaimon's, to start where it does not run yet.
        @test K.uses_kaimons_qdrant(K.Config()) && !K.uses_kaimons_qdrant(K.Config(; qdrant_url = "http://127.0.0.1:6399"))
        @test !withenv(() -> K.uses_kaimons_qdrant(K.Config()), "KAIMON_CONFIG_DIR" => joinpath(dir, "no-kaimon"))
        mkpath(joinpath(cdir, "qdrant"))
        record(pid) = write(joinpath(cdir, "qdrant", "server.json"),
                           JSON.json(Dict("host" => gethostname(), "pid" => pid, "port" => 6399, "key" => "k1", "heartbeat" => time())))
        record(getpid())
        @test K.kaimon_qdrant() == ("http://127.0.0.1:6399", "k1") && K.uses_kaimons_qdrant(K.Config(; qdrant_url = "http://localhost:6399/"))
        # Kept on it once pinned, though the process moves to a cache folder of its own (the service's Kaimon's).
        withenv("KAIMON_QDRANT_STORAGE" => nothing) do
            @test withenv(K.kaimon_qdrant, "KAIMON_CACHE_DIR" => mktempdir()) === nothing
            K.pin_qdrant_storage!()
            @test withenv(K.kaimon_qdrant, "KAIMON_CACHE_DIR" => mktempdir()) == ("http://127.0.0.1:6399", "k1")
        end
        record(0)
        @test K.kaimon_qdrant() === nothing
        write(joinpath(kdir, "search.json"), JSON.json(Dict("qdrant" => Dict("url" => "https://q.example/", "api_key" => "k2"))))
        @test K.kaimon_qdrant() == ("https://q.example", "k2")
    end
    # The messages, plain where the output is not a terminal.
    io = IOBuffer()
    K.say(:ok, "Done", "run `zemi open`", ("The site", "http://localhost:8000", "a note"); io)
    @test String(take!(io)) == "✓ Done\n  run zemi open\n  The site    http://localhost:8000   a note\n"
    # A label longer than the others is still set apart from its value.
    K.say(:ok, "Done", ("A browser new to it", "http://localhost:8000/x"); io)
    @test String(take!(io)) == "✓ Done\n  A browser new to it  http://localhost:8000/x\n"
end

@zset "the personal installers agree" begin
    # The Windows and the macOS/Linux installers pull the embedding model Zemi's default layers use, bring
    # Kaimon up to its latest release, and have it set itself up with that model.
    kaimon = Base.require(Base.PkgId(Base.UUID("d3856c55-31fd-4246-b7e8-380411123c01"), "Kaimon"))
    bat = read(joinpath(pkgdir(K), "deploy", "windows", "install.bat"), String)
    sh = read(joinpath(pkgdir(K), "deploy", "install-personal.sh"), String)
    pulled_bat = [m.captures[1] for m in eachmatch(r"'([\w.-]+:[\w.-]+)'", match(r"foreach \(\$model in ([^)]*)\)", bat).captures[1])]
    pulled_sh = split(match(r"for model in ([^;]*); do ollama pull", sh).captures[1])
    wanted = unique(l.model for l in K.default_layers())
    @test Set(pulled_bat) == Set(pulled_sh) == Set(wanted)
    @test occursin("Pkg.Apps.update(`\"Kaimon`\")", bat) && occursin("Pkg.Apps.update(\"Kaimon\")", sh)
    @test occursin("'kaimon --setup-defaults --embedding-model $(only(wanted))'", bat) &&
          occursin("\"\$kaimon\" --setup-defaults --embedding-model $(only(wanted))", sh)
    # Kaimon has what the installers ask of it.
    @test hasmethod(kaimon.setup_defaults!, Tuple{}, (:embedding_model,))
    # A KaimonGate in the global environment is updated by both, unless it is a dev or path install.
    gate = string(Base.PkgId(kaimon.KaimonGate).uuid)
    for f in (bat, sh)
        @test occursin("Base.UUID(\"$gate\")", f) && occursin("!g.is_tracking_path", f) && occursin("Pkg.update(\"KaimonGate\")", f)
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
