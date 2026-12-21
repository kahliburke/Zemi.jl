# Codebases: reading them, their folders and repositories, projects with several, and who may see them.
# Each testset is a statement of the file (see runtests.jl).

@zset "codebase" begin
    dir = mktempdir()
    mkpath(joinpath(dir, "src"))
    write(joinpath(dir, "README.md"), "# Demo\n\nA demo package that adds numbers.\n\n## Use\n\nCall add.\n")
    write(joinpath(dir, "src", "Demo.jl"), """
        module Demo

        \"\"\"Add two numbers.\"\"\"
        add(a, b) = a + b

        # The product, for when adding is not enough.
        mul(a, b) = a * b

        struct Point
            x::Int
        end

        end
        """)
    write(joinpath(dir, "data.bin"), "not code")
    write(joinpath(dir, "Manifest.toml"), "# generated")
    # A link, which could lead out of the codebase to anything on the machine, is not read.
    outside = joinpath(mktempdir(), "secret.toml"); write(outside, "key = \"s3cret\"")
    symlink(outside, joinpath(dir, "notes.toml"))
    @test K.code_files(dir) == ["README.md", "src/Demo.jl"]
    parsed, abstract, sha = K.parse_codebase(dir)
    @test abstract == "A demo package that adds numbers."
    @test [s.title for s in parsed.sections] == ["README.md", "src/Demo.jl", "src/"]   # files first, then directories
    @test [s.level for s in parsed.sections] == [1, 2, 1]
    code = [x.text for x in parsed.pieces if x.section == 2]
    @test any(t -> occursin("Add two numbers", t) && occursin("add(a, b)", t), code)            # docstring with its definition
    @test any(t -> occursin("# The product", t) && occursin("mul(a, b)", t), code)             # comment with its definition
    @test !any(t -> occursin("add(a, b)", t) && occursin("mul(a, b)", t), code)
    @test length(K.chunk_code(parsed)) >= 2

    kb = open_kb(temp_config(layers = Layer[]))
    id = add_codebase!(kb, dir; name = "Demo.jl")
    @test id == "code-demo" && K.document_kind(id) === K.CODEBASE
    @test K.parse_code!(kb, id) && !K.parse_code!(kb, id)                 # unchanged files are not read again
    write(joinpath(dir, "src", "Demo.jl"), read(joinpath(dir, "src", "Demo.jl"), String) * "\nsub(a, b) = a - b\n")
    @test K.parse_code!(kb, id)
    @test occursin("sub(a, b)", K.read_paper(kb, id; section = "Demo"))
    @test only(list_documents(kb; state = "code").documents).id == id

    # Browsing: a tree with directories before files, and definitions named with their docstrings.
    tree = K.code_tree(kb, id)
    @test [c["name"] for c in tree["children"]] == ["src/", "README.md"]
    demo = only(tree["children"][1]["children"])
    @test demo["page"] == "src_Demo_jl" && demo["definitions"] > 0
    defs = K.file_definitions(kb, id, "src/Demo.jl")
    @test [d.name for d in defs] == ["Demo", "add", "mul", "Point", "sub"]
    @test only(d for d in defs if d.name == "add").doc == "Add two numbers."
    @test startswith(only(d for d in defs if d.name == "mul").doc, "The product")
    @test K.code_stats(kb, id).files == 2
    # A file's page is made from its data file: its place, and each definition with its source.
    page = K.code_file_json(kb, only(K.query(kb, "SELECT * FROM papers WHERE doc_id = ?", (id,))), demo)
    @test page["codebase"]["slug"] == "code-demo" && page["path"] == "src/Demo.jl" && page["dirs"] == ["src"] && page["fence"] == "julia"
    @test [d["name"] for d in page["definitions"]] == ["Demo", "add", "mul", "Point", "sub"] && page["notebook"] === nothing
    @test endswith(only(d for d in page["definitions"] if d["name"] == "add")["source"], "add(a, b) = a + b")

    # Sync: a changed codebase is read again, a bare record needs its metadata, and only with
    # `unread` is a recorded paper read.
    add_papers!(kb, ["2609.00001"])
    actions(plan) = Set((t.id, t.action) for t in plan)
    @test actions(sync_plan(kb)) == Set([(id, :classify), ("2609.00001", :metadata)])
    # A classification by another model than the configured summarizer is out of date too.
    classified_by(name) = K.execute!(kb, "INSERT OR REPLACE INTO classifications VALUES (?, ?, 'm', '{}', ?)",
                                     (K.paper_id(kb, id), name, K.now_iso()))
    classified_by("another-model")
    @test only(t for t in sync_plan(kb) if t.action == :classify).reason == "classified by another-model"
    classified_by(kb.config.summarizer)
    @test !any(t -> t.action == :classify, sync_plan(kb))
    K.execute!(kb, "DELETE FROM classifications")
    @test ("2609.00001", :ingest) in actions(sync_plan(kb; unread = true))
    write(joinpath(dir, "src", "More.jl"), "more() = 1\n")
    plan = sync_plan(kb)
    @test only(t for t in plan if t.action == :ingest).reason == "files changed"
    r = sync!(kb; arxiv = false, classify = false, plan = filter(t -> t.action == :ingest, plan))
    @test only(r.ingested).ok && only(r.ingested).parsed && isempty(r.failed)
    @test !any(t -> t.action == :ingest, sync_plan(kb))
    mv(dir, dir * "-moved")
    @test only(t for t in sync_plan(kb) if t.id == id).action == :missing
    close(kb)
end

@zset "a codebase read again redoes only what changed" begin
    dir = mktempdir()
    mkpath(joinpath(dir, "src"))
    long(prefix, n) = join(("$prefix$i() = $i  # " * "x"^200 for i in 1:n), "\n")      # several passages
    write(joinpath(dir, "src", "b.jl"), "b() = 2\n")
    write(joinpath(dir, "src", "c.jl"), long("c", 40))
    write(joinpath(dir, "src", "d.jl"), long("d", 40))
    kb = open_kb(temp_config(layers = Layer[]))
    id = add_codebase!(kb, dir; name = "Keep")
    @test K.parse_code!(kb, id)
    pid = K.paper_id(kb, id)
    numbers() = Dict(String(r.title) => Int(r.ord) for r in K.query(kb, "SELECT ord, title FROM sections WHERE paper_id = ?", (pid,)))
    # What a layer would embed, as (key, text) pairs: for passages and for whole files.
    units(unit) = Set((u.key, K.text_sha(u.text)) for u in K.units(kb, Layer(; name = "t", model = "m", unit), id))
    before, chunks_before, sections_before = numbers(), units(:chunk), units(:section)
    # A file added first in order, one removed, one grown.
    write(joinpath(dir, "src", "a.jl"), "a() = 1\n")
    rm(joinpath(dir, "src", "b.jl"))
    write(joinpath(dir, "src", "c.jl"), long("e", 20) * "\n" * long("c", 40))      # grown at its start, which a layer embeds
    @test K.parse_code!(kb, id)
    after = numbers()
    # Every other file and directory keeps its number; the new file takes one never used.
    @test [after[f] for f in ("src/c.jl", "src/d.jl", "src/")] == [before[f] for f in ("src/c.jl", "src/d.jl", "src/")]
    @test after["src/a.jl"] == maximum(values(before)) + 1 && !haskey(after, "src/b.jl")
    # So only the changed files' passages and sections are embedded again (and summarized again,
    # summaries being kept by the same numbers); a passage is numbered within its file.
    file_of(key) = (n = parse(Int, split(key, ':')[3]); n >= K.CHUNK_STRIDE ? n ÷ K.CHUNK_STRIDE : n)
    redo(now, was) = Set(file_of(k) for (k, _) in setdiff(now, was))
    @test redo(units(:chunk), chunks_before) == Set([after["src/a.jl"], after["src/c.jl"]])
    @test redo(units(:section), sections_before) == Set([after["src/a.jl"], after["src/c.jl"]])
    # Shown by path all the same, whatever the numbers.
    outline = K.format_paper(kb, id)
    @test findfirst("src/a.jl", outline)[1] < findfirst("src/c.jl", outline)[1] < findfirst("src/d.jl", outline)[1]
    # A file gone leaves its number unused while anything is still kept under it.
    K.execute!(kb, """INSERT INTO summaries (paper_id, unit_key, summarizer, model, prompt_version, input_sha, text, created_at)
                      VALUES (?, ?, 's', 'm', 1, 'x', 'about a.jl', 'now')""",
               (pid, "s:$id:$(after["src/a.jl"])"))
    rm(joinpath(dir, "src", "a.jl"))
    K.parse_code!(kb, id)
    write(joinpath(dir, "src", "f.jl"), "f() = 6\n")
    K.parse_code!(kb, id)
    @test numbers()["src/f.jl"] > after["src/a.jl"]
    @test K.parse_codebase(dir)[1].sections[1].ord == 1                          # read with no earlier numbers
    close(kb)
end

@zset "codebases from their folders and repositories" begin
    @test K.clone_url("git@github.com:ada/demo.jl.git") == K.clone_url("https://ada@github.com/ada/demo.jl/") ==
          K.clone_url("https://github.com/ada/demo.jl") == "https://github.com/ada/demo.jl.git"
    @test K.github_repo("https://github.com/ada/demo.jl") == ("ada", "demo.jl") && K.github_repo("/srv/demo.git") === nothing
    @test K.is_repository("https://github.com/ada/demo") && K.is_repository("git@github.com:ada/demo") && !K.is_repository("code-demo")

    # A repository with a commit naming a task, and a knowledge base whose project links it by its address.
    origin = mktempdir()
    gito(args...) = run(pipeline(`git -C $origin -c user.name=Ada -c user.email=ada@x.org -c commit.gpgsign=false $args`; stdout = devnull, stderr = devnull))
    gito("init", "-q", "-b", "main")
    write(joinpath(origin, "a.jl"), "f() = 1\n"); gito("add", "a.jl"); gito("commit", "-q", "-m", "Add f\n\nTasks: RP-1")
    kb = open_kb(temp_config(; layers = Layer[]))          # nothing to embed: a codebase is read here
    me = K.person("Rowan")
    K.create_project!(kb, "Repo"; key = "RP", by = me)
    K.create_task!(kb, "RP", "Write f"; by = me)
    try
        K.SHARED_MODE[] = true
        # A repository the knowledge base does not have is added only by someone who may add sources;
        # one it has may be linked by anyone who can change the project.
        @test_throws "paper.add" K.project_codebase!(kb, "RP", "file://$origin"; add = false, by = me)
        @test_throws "paper.add" K.create_project!(kb, "Too"; key = "TO", codebase = "file://$origin", add_codebase = false, by = me)
        @test K.scalar(kb, "SELECT count(*) FROM papers WHERE kind = 'code'") == 0
        K.project_codebase!(kb, "RP", "file://$origin"; by = me)
        id = K.project_codebase(kb, "RP")
        @test startswith(id, "code-") && K.codebase_dir(kb, id) == K.clone_dir(kb.config, id)
        # Added with the project, it is read at once: fetched, and read from the clone.
        reading = only(j for j in lock(() -> collect(values(K.JOBS)), K.JOBS_LOCK) if j.name == "ingest $id")
        @test wait(reading).status == :done && isfile(joinpath(K.clone_dir(kb.config, id), "a.jl")) && K.codebase_read(kb, id)
        K.create_project!(kb, "Too"; key = "TO", codebase = "file://$origin", add_codebase = false, by = me)
        @test only(p for p in K.projects(kb) if p.key == "TO").codebase == id
        @test count(j -> j.name == "ingest $id", lock(() -> collect(values(K.JOBS)), K.JOBS_LOCK)) == 1   # linked, not read again
        # Its commits, against their tasks.
        @test K.read_commits!(kb, id) == 1
        @test [c.subject for c in K.task(kb, "RP-1").commits] == ["Add f"]
        # New commits on another branch arrive with the next fetch.
        gito("checkout", "-q", "-b", "side")
        # A task of a project not linked to the codebase is not this codebase's to record or move.
        K.create_project!(kb, "Elsewhere"; key = "OX", by = me)
        K.create_task!(kb, "OX", "Not this codebase's"; status = "in_progress", by = me)
        write(joinpath(origin, "b.jl"), "g() = 2\n"); gito("add", "b.jl"); gito("commit", "-q", "-m", "Add g\n\nTasks: RP-1\nFixes OX-1")
        @test K.fetch_codebase!(kb, id) && K.read_commits!(kb, id) == 1
        @test [c.subject for c in K.task(kb, "RP-1").commits] == ["Add f", "Add g"] && occursin("+g() = 2", K.task_diff(kb, "RP-1"))
        @test isempty(K.task(kb, "OX-1").commits) && K.task(kb, "OX-1").status == "in_progress"
        # A repository that can't be fetched says what git said; one with none recorded, how to link one.
        K.execute!(kb, "UPDATE papers SET remote = ? WHERE doc_id = ?", ("file:///no/such/repo", id))
        rm(K.clone_dir(kb.config, id); recursive = true)
        @test !K.fetch_codebase!(kb, id) && occursin("/no/such/repo", K.codebase_problem(kb, id))
        K.execute!(kb, "UPDATE papers SET remote = NULL WHERE doc_id = ?", (id,))
        @test occursin("project_codebase", K.codebase_problem(kb, id)) && K.codebase_dir(kb, id) == ""
        # Outside shared mode a codebase is read from its directory, and records the repository it is a clone of.
        K.SHARED_MODE[] = false
        local_id = K.add_codebase!(kb, origin; name = "local")
        @test K.codebase_dir(kb, local_id) == origin && ismissing(K.scalar(kb, "SELECT remote FROM papers WHERE doc_id = ?", (local_id,)))
        gito("remote", "add", "origin", "git@github.com:ada/local.git")
        K.record_remotes!(kb)
        @test K.scalar(kb, "SELECT remote FROM papers WHERE doc_id = ?", (local_id,)) == "https://github.com/ada/local.git"
        # Added from the Manage page, by its repository's address or a folder here: one by its address is
        # read from a clone of it, fetched with the others; a folder is read where it is.
        url_id = K.add_codebase_from!(kb, "file://$(dirname(origin))/$(basename(origin))")
        @test K.codebase_dir(kb, url_id) == K.clone_dir(kb.config, url_id)
        # Not fetched yet: the status says so, and reading it says why it can't.
        @test occursin("not fetched", K.codebase_problem(kb, url_id))
        @test occursin("is not fetched from", only(t.reason for t in K.sync_plan(kb) if t.id == url_id))
        @test_throws "can't be read here" K.parse_code!(kb, url_id)
        @test K.fetch_codebases!(kb) == 1 && isfile(joinpath(K.clone_dir(kb.config, url_id), "a.jl"))   # not the one from a folder
        @test K.codebase_dir(kb, K.add_codebase_from!(kb, origin)) == origin
        @test_throws "No folder" K.add_codebase_from!(kb, joinpath(origin, "nothing-here"))
        K.SHARED_MODE[] = true
        # In a shared service, a folder of its machine is added by someone who may change its
        # configuration, and read where it is, not fetched; a project may be linked to it by its path.
        curator = K.Caller(nothing, "Bea", "", Set(["read", "paper.add", "tasks.edit"]), :token, nothing)
        folder = mktempdir()
        write(joinpath(folder, "c.jl"), "h() = 3\n")
        @test_throws "config.edit" K.add_codebase_from!(kb, folder; caller = curator)
        @test_throws "config.edit" K.project_codebase!(kb, "RP", folder; by = me, caller = curator)
        folder_id = K.add_codebase_from!(kb, folder)
        page(cid) = K.codebase_page_json(kb, only(K.query(kb, "SELECT * FROM papers WHERE doc_id = ?", (cid,))))
        @test !K.codebase_read(kb, folder_id) && !page(folder_id)["read"]          # its page says so, not 0 files
        @test K.codebase_dir(kb, folder_id) == folder && K.parse_code!(kb, folder_id)
        @test K.codebase_read(kb, folder_id) && page(folder_id)["read"] && page(folder_id)["files"] == 1
        @test K.fetch_codebases!(kb) == 0                  # each is read from its folder (that one too, added from it since)
        K.project_codebase!(kb, "OX", folder * "/"; by = me, caller = curator)   # known: linked by its path
        @test only(p for p in K.projects(kb) if p.key == "OX").codebase == folder_id
        # One whose folder is on another machine is read from its repository's clone.
        @test K.codebase_dir(kb, local_id) == origin
        K.execute!(kb, "UPDATE papers SET source_path = '/elsewhere/local', remote = ? WHERE doc_id = ?", ("file://$origin", local_id))
        @test K.codebase_dir(kb, local_id) == K.clone_dir(kb.config, local_id)
        K.execute!(kb, "UPDATE papers SET remote = NULL WHERE doc_id = ?", (local_id,))
        @test occursin("/elsewhere/local is gone", K.codebase_problem(kb, local_id))
        # A shared service clones from https:// or ssh only: not from its own disk.
        K.LOCAL_REPOSITORIES[] = false
        @test_throws "https:// or ssh" K.add_codebase_from!(kb, "file://$origin")
        @test_throws "https:// or ssh" K.link_repository!(kb, "/srv/elsewhere/repo")
        K.LOCAL_REPOSITORIES[] = true
        # Another owner's repository of the same name is another codebase.
        a_id, b_id = K.link_repository!(kb, "https://github.com/ada/tools.jl"), K.link_repository!(kb, "https://github.com/bea/tools.jl")
        @test a_id == "code-tools" && b_id == "code-bea-tools" && K.link_repository!(kb, "https://github.com/ada/tools.jl") == a_id
    finally
        K.SHARED_MODE[] = false
        empty!(K.FETCH_PROBLEMS)
        close(kb)
    end

    # As a GitHub App: a token signed with its key, an installation token per repository kept until
    # near its expiry, given to git in the environment, and a hint where it is not installed.
    dir = mktempdir()
    key, pub = joinpath(dir, "app.pem"), joinpath(dir, "app.pub")
    run(pipeline(`openssl genrsa -out $key 2048`; stderr = devnull)); run(pipeline(`openssl rsa -in $key -pubout -out $pub`; stderr = devnull))
    app = K.GitHubApp(; client_id = "Iv-test", private_key = key)
    jwt = K.app_jwt(app; now = 1_000_000)
    head, payload, sig = split(jwt, '.')
    @test K.JSON.parse(String(K.base64url_decode(payload))) == Dict("iat" => 999_940, "exp" => 1_000_540, "iss" => "Iv-test")
    write(joinpath(dir, "sig"), K.base64url_decode(sig))
    @test success(pipeline(`openssl dgst -sha256 -verify $pub -signature $(joinpath(dir, "sig"))`; stdin = IOBuffer("$head.$payload"), stdout = devnull))
    minted = Ref(0)
    port = 18000 + rand(0:999)
    server = K.HTTP.serve!("127.0.0.1", port) do req
        startswith(K.HTTP.header(req, "Authorization"), "Bearer ") || return K.HTTP.Response(401)
        req.target == "/app" && return K.HTTP.Response(200, K.JSON.json(Dict("slug" => "kb-test")))
        req.target == "/repos/ada/demo.jl/installation" && return K.HTTP.Response(200, K.JSON.json(Dict("id" => 7)))
        req.target == "/app/installations/7/access_tokens" || return K.HTTP.Response(404)
        minted[] += 1
        K.HTTP.Response(201, K.JSON.json(Dict("token" => "tok-$(minted[])", "expires_at" => "2099-01-01T00:00:00Z")))
    end
    saved = K.GITHUB_API[]
    try
        K.GITHUB_API[] = "http://127.0.0.1:$port"
        c = temp_config(; shared = K.SharedConfig(; github_app = app))
        a = K.repository_access(c, "https://github.com/ada/demo.jl")
        @test a.hint === nothing && a.env["GIT_CONFIG_KEY_0"] == "http.https://github.com/.extraheader" &&
              a.env["GIT_CONFIG_VALUE_0"] == "Authorization: Basic " * K.base64encode("x-access-token:tok-1")
        @test K.repository_access(c, "https://github.com/ada/demo.jl").env == a.env && minted[] == 1   # kept
        other = K.repository_access(c, "https://github.com/ada/other")
        @test isempty(other.env) && other.hint == "the GitHub App is not installed on ada/other (https://github.com/apps/kb-test/installations/new)"
        @test isempty(K.repository_access(c, "file:///srv/demo").env)                                 # not GitHub
        @test isempty(K.repository_access(temp_config(), "https://github.com/ada/demo.jl").env)       # no App
        # A codebase new from a repository read as the App, a private one, is open only to its projects' members.
        app_kb = open_kb(c)
        access(id) = K.scalar(app_kb, "SELECT access FROM papers WHERE doc_id = ?", (id,))
        @test access(K.link_repository!(app_kb, "https://github.com/ada/demo.jl")) == "projects"
        @test access(K.link_repository!(app_kb, "https://github.com/ada/other")) == "open"
        close(app_kb)
    finally
        K.GITHUB_API[] = saved
        empty!(K.APP_TOKENS); K.APP_SLUG[] = ""
        close(server)
    end
end

@zset "projects with several codebases" begin
    # Repositories, each with a commit naming a task.
    function repo(name, message = "Add $name")
        dir = mktempdir()
        g(args...) = run(pipeline(`git -C $dir -c user.name=Ada -c user.email=ada@x.org -c commit.gpgsign=false $args`; stdout = devnull, stderr = devnull))
        g("init", "-q", "-b", "main")
        write(joinpath(dir, "$name.jl"), "$name() = 1\n"); g("add", "."); g("commit", "-q", "-m", message)
        return dir
    end
    kb = open_kb(temp_config(; layers = Layer[]))
    me = K.person("Rowan")
    a, b = repo("tides", "Add tides\n\nTasks: MC-1"), repo("shore", "Add shore\n\nTasks: MC-1")
    ida, idb = K.add_codebase!(kb, a; name = "tides"), K.add_codebase!(kb, b; name = "shore")
    K.create_project!(kb, "Many"; key = "MC", codebase = ida, by = me)
    K.create_task!(kb, "MC", "Both"; by = me)
    @test K.project_codebase!(kb, "MC", idb; by = me) == [idb]
    @test K.project_codebase!(kb, "MC", idb; by = me) == [idb]                    # linked once
    @test [(c.id, c.main) for c in K.project_codebases(kb, "MC")] == [(ida, true), (idb, false)]
    @test only(K.projects(kb)).codebase == ida && only(K.projects(kb)).codebases == [ida, idb]
    # An agent in either one's directory finds the project.
    @test [p.key for p in K.projects(kb; path = joinpath(b, "src"))] == ["MC"] && [p.key for p in K.projects(kb; path = a)] == ["MC"]
    # The commits of both are recorded against its tasks.
    @test K.read_all_commits!(kb) == 2
    @test sort([c.subject for c in K.task(kb, "MC-1").commits]) == ["Add shore", "Add tides"]
    @test K.code_activity(kb, "MC")["totals"]["commits"] == 2
    # `@code:` is in the main one; the picker names the others' files with their codebase.
    K.parse_code!(kb, ida); K.parse_code!(kb, idb)
    @test issubset(["tides.jl", "$idb:shore.jl"], [h.target for h in K.at_reference_matches(kb, "code:s"; project = "MC")])
    K.link_at_references!(kb, "MC-1", "See @code:tides.jl"; by = me)
    @test any(l -> l.kind == "code" && l.target == "$ida:tides.jl", K.task(kb, "MC-1").links)
    # Another made main comes first; the map and the library have them all.
    K.project_codebase!(kb, "MC", idb; main = true, by = me)
    @test K.project_codebase(kb, "MC") == idb && only(K.projects(kb)).codebases == [idb, ida]
    m = K.read_project_map(K.JSON.parse(K.JSON.json(K.project_map(kb, "MC"))))
    @test Set((f.codebase, f.path) for f in m.code) == Set([(idb, "shore.jl"), (ida, "tides.jl")])
    @test [x.target for x in K.library(kb, "MC") if x.id == 0] == [idb, ida]
    @test K.library_holding(kb, "codebase", ida)["MC"].id == 0
    # Unlinking the main one leaves the next main; one not linked is not added to unlink it.
    @test_throws "not one of the project's codebases" K.project_codebase!(kb, "MC", "https://github.com/ada/elsewhere"; remove = true, by = me)
    @test ismissing(K.scalar(kb, "SELECT 1 FROM papers WHERE remote LIKE '%elsewhere%'"))
    @test K.project_codebase!(kb, "MC", b; remove = true, by = me) == [idb]                  # by its folder
    @test [(c.id, c.main) for c in K.project_codebases(kb, "MC")] == [(ida, true)] && isempty(K.projects(kb; path = b))

    # A knowledge base from before keeps each project's one codebase, as its main one.
    foreach(t -> K.execute!(kb, "DROP TABLE $t"), ("project_codebases", "org_repositories", "code_orgs"))
    K.execute!(kb, "ALTER TABLE papers DROP COLUMN repository_archived_at")
    K.execute!(kb, "ALTER TABLE projects ADD COLUMN codebase_id INTEGER REFERENCES papers(id) ON DELETE SET NULL")
    K.execute!(kb, "UPDATE projects SET codebase_id = ? WHERE key = 'MC'", (K.paper_id(kb, idb),))
    foreach(sql -> K.execute!(kb, sql), K.MIGRATIONS[32])
    @test [(c.id, c.main) for c in K.project_codebases(kb, "MC")] == [(idb, true)]
    @test !any(r -> r.name == "codebase_id", K.query(kb, "PRAGMA table_info(projects)"))

    # An organization's repositories, listed by a stand-in for GitHub's API: forks and archived ones
    # left out.
    @test K.named_org("https://github.com/ada-lab") == K.named_org("github.com/ada-lab/") == K.named_org("org:ada-lab") == ("github.com", "ada-lab")
    @test K.named_org("https://github.com/ada-lab/reef") === nothing && K.named_org("code-reef") === nothing
    dirs = Dict(n => repo(n) for n in ("reef", "kelp", "old", "lagoon"))
    entry(name; fork = false, archived = false) = Dict{String,Any}("name" => name, "clone_url" => "file://$(dirs[name])", "fork" => fork,
                                                                   "archived" => archived, "owner" => Dict("login" => "ada-lab"))
    listing = Any[entry("reef"), entry("kelp"; fork = true), entry("old"; archived = true)]
    port = 19000 + rand(0:999)
    server = K.HTTP.serve!("127.0.0.1", port) do req
        startswith(req.target, "/orgs/ada-lab/repos?") && return K.HTTP.Response(200, K.JSON.json(listing))
        startswith(req.target, "/orgs/ada-lab/installation") && return K.HTTP.Response(200, K.JSON.json(Dict("id" => 9)))
        req.target == "/app/installations/9/access_tokens" &&
            return K.HTTP.Response(201, K.JSON.json(Dict("token" => "tok", "expires_at" => "2099-01-01T00:00:00Z")))
        startswith(req.target, "/installation/repositories?") && K.HTTP.header(req, "Authorization") == "Bearer tok" &&
            return K.HTTP.Response(200, K.JSON.json(Dict("repositories" => [listing; Dict("name" => "x", "clone_url" => "file:///x",
                                                                                         "owner" => Dict("login" => "elsewhere"))])))
        K.HTTP.Response(404)
    end
    saved = K.GITHUB_API[]
    try
        K.GITHUB_API[] = "http://127.0.0.1:$port"
        K.create_project!(kb, "Lab"; key = "LB", by = me)
        @test_throws "paper.add" K.project_codebase!(kb, "LB", "github.com/ada-lab"; add = false, by = me)
        # Listed, its repositories are candidates to choose from: none linked or read.
        @test isempty(K.project_codebase!(kb, "LB", "github.com/ada-lab"; by = me))
        @test isempty(K.project_codebases(kb, "LB"))
        o = only(K.project_orgs(kb, "LB"))
        @test o.owner == "ada-lab" && !o.auto && !isempty(o.listed_at) && isempty(o.problem)
        @test [(r.name, r.fork, r.archived, r.new, r.codebase) for r in o.repositories] ==
              [("kelp", true, false, false, ""), ("old", false, true, false, ""), ("reef", false, false, false, "")]
        # Chosen, with a repository of no organization, mixed in one call.
        solo = repo("solo")
        reef_url, kelp_url = "file://$(dirs["reef"])", "file://$(dirs["kelp"])"
        linked = K.project_codebase!(kb, "LB", "$reef_url, file://$solo"; read = false, by = me)
        reef, solo_id = linked
        @test [(c.id, c.org) for c in K.project_codebases(kb, "LB")] == [(reef, "ada-lab"), (solo_id, "")]
        @test only(r.codebase for r in only(K.project_orgs(kb, "LB")).repositories if r.name == "reef") == reef
        # One unlinked is declined; so is one named without being linked. A later listing links neither.
        K.project_codebase!(kb, "LB", reef; remove = true, by = me)
        @test isempty(K.project_codebase!(kb, "LB", kelp_url; remove = true, by = me))
        @test [(r.name, r.declined) for r in only(K.project_orgs(kb, "LB")).repositories] == [("kelp", true), ("old", false), ("reef", true)]
        # Listed again a day later: a new repository is a candidate, marked new; one archived since is marked.
        K.project_codebase!(kb, "LB", reef_url; read = false, by = me)                # chosen again: no longer declined
        push!(listing, entry("lagoon")); listing[1]["archived"] = true
        @test K.list_code_orgs!(kb) == 0                                             # not due yet
        @test K.list_code_orgs!(kb; now = K.Dates.now(K.UTC) + K.Dates.Day(1)) == 0
        rs = Dict(r.name => r for r in only(K.project_orgs(kb, "LB")).repositories)
        @test rs["lagoon"].new && isempty(rs["lagoon"].codebase) && !rs["reef"].declined && rs["reef"].archived
        @test only(c.archived for c in K.project_codebases(kb, "LB") if c.id == reef)
        # Linking new ones as they appear: those not declined, archived or forks, read together.
        @test K.project_codebase!(kb, "LB", "github.com/ada-lab"; auto = true, by = me) == [K.link_repository!(kb, "file://$(dirs["lagoon"])")]
        lagoon = K.project_codebases(kb, "LB")[end].id
        reading = only(j for j in lock(() -> collect(values(K.JOBS)), K.JOBS_LOCK) if j.name == "ingest $lagoon")
        @test wait(reading).status == :done && K.codebase_read(kb, lagoon)
        @test only(K.project_orgs(kb, "LB")).auto
        # One the organization no longer lists is marked gone, not unlinked.
        filter!(r -> r["name"] != "reef", listing)
        K.list_org!(kb, Int(K.scalar(kb, "SELECT id FROM code_orgs")); read = false)
        @test [(c.id, c.gone) for c in K.project_codebases(kb, "LB")] == [(solo_id, false), (reef, true), (lagoon, false)]
        # No longer listed, the organization's chosen codebases stay.
        @test isempty(K.project_codebase!(kb, "LB", "org:ada-lab"; remove = true, by = me))
        @test isempty(K.project_orgs(kb, "LB")) && [c.id for c in K.project_codebases(kb, "LB")] == [solo_id, reef, lagoon]
        @test all(c -> c.org == "", K.project_codebases(kb, "LB"))
        K.project_codebase!(kb, "LB", "github.com/ada-lab"; by = me)
        # Declined without being linked, and offered again.
        kelp_remote = K.clone_url(kelp_url)
        @test isempty(K.project_codebase!(kb, "LB", kelp_url; remove = true, by = me))
        @test only(r.declined for r in only(K.project_orgs(kb, "LB")).repositories if r.name == "kelp")
        K.choose_org!(kb, K.project_id(kb, "LB"), "github.com", "ada-lab"; undecline = [kelp_url], by = "Rowan")
        @test !only(r.declined for r in only(K.project_orgs(kb, "LB")).repositories if r.name == "kelp")
        # Chosen through the organization: linked, and unlinked (declined).
        @test K.choose_org!(kb, K.project_id(kb, "LB"), "github.com", "ada-lab"; take = [kelp_url], read = false, by = "Rowan") ==
              [K.link_repository!(kb, kelp_url)]
        kelp = K.project_codebases(kb, "LB")[end].id
        K.choose_org!(kb, K.project_id(kb, "LB"), "github.com", "ada-lab"; untake = [kelp], by = "Rowan")
        @test !any(c -> c.id == kelp, K.project_codebases(kb, "LB")) &&
              only(r.declined for r in only(K.project_orgs(kb, "LB")).repositories if r.remote == kelp_remote)
        @test_throws "not one of ada-lab's repositories" K.choose_org!(kb, K.project_id(kb, "LB"), "github.com", "ada-lab";
                                                                         take = ["file:///elsewhere"], by = "Rowan")
        # The knowledge base lists one for itself the same way: those chosen are added to it, in no project.
        @test isempty(K.add_org!(kb, nothing, "github.com", "ada-lab"; by = "Rowan"))
        mine = only(K.code_orgs(kb, nothing))
        @test mine.owner == "ada-lab" && Set(r.codebase for r in mine.repositories) == Set([kelp, "", lagoon])   # in it already, or not
        dirs["tides-db"] = repo("tides-db")
        push!(listing, entry("tides-db"))
        K.list_org!(kb, Int(K.scalar(kb, "SELECT id FROM code_orgs WHERE project_id IS NULL")); read = false)
        db_url = "file://$(dirs["tides-db"])"
        @test only(r for r in only(K.code_orgs(kb, nothing)).repositories if r.name == "tides-db").codebase == ""
        db = only(K.choose_org!(kb, nothing, "github.com", "ada-lab"; take = [db_url], read = false, by = "Rowan"))
        @test K.codebase_id(kb, db_url; add = false) == K.paper_id(kb, db) && !any(c -> c.id == db, K.project_codebases(kb, "LB"))
        @test only(r for r in only(K.code_orgs(kb, nothing)).repositories if r.name == "tides-db").codebase == db
        @test_throws "Documents page" K.choose_org!(kb, nothing, "github.com", "ada-lab"; untake = [db], by = "Rowan")
        @test only(K.project_orgs(kb, "LB")).owner == "ada-lab"                       # each scope its own
        K.remove_org!(kb, nothing, "github.com", "ada-lab")
        @test isempty(K.code_orgs(kb, nothing)) && !isempty(K.project_orgs(kb, "LB"))
        # A listing that fails is kept with the organization.
        K.execute!(kb, "UPDATE code_orgs SET owner = 'nobody'")
        @test_throws "No GitHub organization" K.list_org!(kb, Int(K.scalar(kb, "SELECT id FROM code_orgs")))
        @test occursin("nobody", only(K.project_orgs(kb, "LB")).problem)
        # As the GitHub App, where it is installed for the organization: the repositories of its installation that are the organization's.
        dir = mktempdir()
        key = joinpath(dir, "app.pem")
        run(pipeline(`openssl genrsa -out $key 2048`; stderr = devnull))
        c = temp_config(; shared = K.SharedConfig(; github_app = K.GitHubApp(; client_id = "Iv-test", private_key = key)))
        @test [r.name for r in K.org_repositories(c, "ada-lab")] == ["kelp", "old", "lagoon", "tides-db"]
    finally
        K.GITHUB_API[] = saved
        empty!(K.APP_TOKENS)
        close(server)
        close(kb)
    end
end

@zset "the codebases page" begin
    # It offers adding one, with or without any there yet.
    kb = open_kb(temp_config())
    try
        dir, public = mktempdir(), mktempdir()
        @test isempty(K.write_code_site(kb, dir, public))
        page = read(joinpath(dir, "index.md"), String)
        @test occursin("<KBCodebases none />", page) && occursin("<KBUpload codebases />", page)
        # An open codebase's page and each of its files' are made from their templates and data files.
        # One open only to its projects' members is not built into the site, which every reader is served.
        reef, tide = mktempdir(), mktempdir()
        write(mkpath(joinpath(reef, "src")) * "/Reef.jl", "\"Grow the reef.\"\ngrow(x) = x + 1\n")
        write(joinpath(tide, "tide.jl"), "tide(t) = sin(t)\n")
        open_id, closed_id = K.add_codebase!(kb, reef; name = "Reef"), K.add_codebase!(kb, tide; name = "Tide")
        K.parse_code!(kb, open_id); K.parse_code!(kb, closed_id)
        K.set_document_access!(kb, closed_id, "projects")
        site, public = mktempdir(), mktempdir()
        in_site(path...) = joinpath(site, "code", path...)
        in_public(path...) = joinpath(public, path...)
        write(K.landscape_path(kb.config), K.JSON.json(Dict("papers" => [Dict("id" => open_id), Dict("id" => closed_id)], "clusters" => [])))
        nav = write_site(kb, site, public; related = false)
        @test nav.code == ["Reef" => "code/code-reef/index.md"]
        @test read(in_site("code-reef", "index.md"), String) == K.template_markdown("codebase") &&
              read(in_site("code-reef", "files", "src_Reef_jl.md"), String) == K.template_markdown("code")
        page = K.JSON.parsefile(in_public("kb-data", "codebase", "code-reef", "index.json"))
        @test page["title"] == "Reef" && page["files"] == 1 && page["access"] == "open" &&
              page["tree"] == "/code/code-reef.json" && page["pages"] == "/kb/code/code-reef/files/"
        @test K.JSON.parsefile(in_public("code", "code-reef.json"))["id"] == open_id &&
              K.JSON.parsefile(in_public("kb-data", "code", "code-reef", "src_Reef_jl.json"))["path"] == "src/Reef.jl"
        @test !ispath(in_site("code-tide")) && !ispath(in_public("code", "code-tide.json")) &&
              !ispath(in_public("kb-data", "codebase", "code-tide")) && !ispath(in_public("kb-data", "code", "code-tide"))
        # A link to a codebase leads to the stub of its page, and there is none to one the site leaves out.
        @test K.document_page_source(kb, open_id) == "code/code-reef/index.md" && isfile(joinpath(site, K.document_page_source(kb, open_id)))
        @test K.document_page_source(kb, closed_id) === nothing
        @test occursin("docpage = {kb/code/code-reef/index.md}", K.bib_entry(kb, open_id)) &&
              !occursin("docpage", K.bib_entry(kb, closed_id))
        listing = read(in_site("index.md"), String)
        @test occursin("[Reef](./code-reef/index.md)", listing) && !occursin("Tide", listing) &&
              occursin("<KBCodebases />", listing) && occursin("<KBUpload codebases manage />", listing)
        @test [p["id"] for p in K.JSON.parsefile(in_public("landscape.json"))["papers"]] == [open_id]
        # Closed after the site was written, it leaves the site as the site is written again.
        K.set_document_access!(kb, open_id, "projects")
        write_site(kb, site, public; related = false)
        @test !ispath(in_site("code-reef", "index.md")) && !ispath(in_public("code", "code-reef.json")) &&
              !ispath(in_public("kb-data", "codebase", "code-reef", "index.json"))
    finally
        close(kb)
    end
end

@zset "notebooks in codebases" begin
    nb = "try; import KaimonSlate; catch; end\n\n#%% md id=intro\n@md\"\"\"\n# Title\n\nWith \$x\$.\n\"\"\"\n\n#%% code id=setup\nusing Foo\nx = 1\n\n#%% code\n" *
         "\n# ╔═╡ Slate.env · notebook packages\n#   Foo 1.0.0 uuid\n# ╚═╡\n# ╔═╡ Slate.config · settings\n#   format = 2\n# ╚═╡\n"
    cells = K.slate_cells(nb)
    @test [(c.kind, c.id) for c in cells] == [("md", "intro"), ("code", "setup"), ("code", "")]
    @test cells[1].source == "# Title\n\nWith \$x\$." && cells[2].source == "using Foo\nx = 1" && cells[3].source == ""
    @test K.slate_cells("function f()\n    1\nend\n") === nothing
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

@zset "repository fetches and pushes" begin
    HTTP, JSON = K.HTTP, K.JSON
    origin = mktempdir()
    gito(args...) = run(pipeline(`git -C $origin -c user.name=Ada -c user.email=ada@x.org -c commit.gpgsign=false -c tag.gpgsign=false $args`; stdout = devnull, stderr = devnull))
    gito("init", "-q", "-b", "main")
    write(joinpath(origin, "a.jl"), "f() = 1\n"); gito("add", "a.jl"); gito("commit", "-q", "-m", "Add f")
    clone = joinpath(mktempdir(), "c")
    K.git!(Dict{String,String}(), `clone --quiet -- file://$origin $clone`)
    # Up to date, a clone is not fetched; a new commit or tag at its origin is fetched.
    env = Dict{String,String}()
    @test K.clone_current(env, clone)
    write(joinpath(origin, "b.jl"), "g() = 2\n"); gito("add", "b.jl"); gito("commit", "-q", "-m", "Add g")
    @test !K.clone_current(env, clone)
    # Git's maintenance after the fetch runs before git returns, not detached from it.
    trace = joinpath(mktempdir(), "trace.json")
    K.git!(Dict("GIT_TRACE2_EVENT" => trace), `-C $clone fetch --quiet --prune --tags origin`)
    @test occursin("\"maintenance\"", read(trace, String)) && !occursin("\"label\":\"detach\"", read(trace, String))
    @test K.clone_current(env, clone)
    gito("tag", "-a", "v1", "-m", "One")
    @test !K.clone_current(env, clone)
    K.git!(env, `-C $clone fetch --quiet --prune --tags origin`)
    @test K.clone_current(env, clone)
    gito("tag", "-d", "v1")                                   # gone there, so to be pruned here
    @test !K.clone_current(env, clone)

    # The config: a webhook's secret from a file or the environment, never in the config itself, and
    # with one, the fetches between pushes far apart.
    @test K.shared_config(Dict()).fetch_every == 60 && K.shared_config(Dict("fetch_every" => 120)).fetch_every == 120
    @test K.shared_config(Dict("github_webhook_secret" => "env:HOOK")).fetch_every == 900
    @test K.shared_config(Dict("github_webhook_secret" => "file:~/hook")).github_webhook_secret == "file:" * K.expand_home("~/hook")
    @test_throws "not the secret itself" K.validate(K.Config(; shared = K.SharedConfig(; github_webhook_secret = "s3cret")))
    @test_throws "at least 10" K.validate(K.Config(; shared = K.SharedConfig(; fetch_every = 1)))

    # GitHub's deliveries, signed with the secret: a push names the codebases read from the repository's clone.
    secret = joinpath(mktempdir(), "hook_secret")
    write(secret, "s3cret\n")
    kb = open_kb(temp_config(; shared = shared_config(github_webhook_secret = "file:$secret"), layers = Layer[]))
    empty!(K.PUSHED)
    try
        K.SHARED_MODE[] = true
        id = K.link_repository!(kb, "https://github.com/ada/tide.jl")
        K.link_repository!(kb, "https://github.com/bea/tide.jl")
        sign(body, key = "s3cret") = "sha256=" * bytes2hex(K.hmac_sha256(Vector{UInt8}(codeunits(key)), Vector{UInt8}(codeunits(body))))
        deliver(event, body; signature = sign(body), method = "POST") =
            K.respond_shared(kb, HTTP.Request(method, "/hooks/github", ["X-GitHub-Event" => event, "X-Hub-Signature-256" => signature,
                                                                        "Content-Type" => "application/json"], body))
        push = JSON.json(Dict("ref" => "refs/heads/main", "repository" => Dict("full_name" => "Ada/Tide.jl")))
        @test deliver("push", push; signature = sign(push, "wrong")).status == 401
        @test deliver("push", push; signature = "").status == 401
        @test deliver("push", push; method = "GET").status == 405
        @test isempty(K.take_pushed!())
        @test deliver("ping", "{}").status == 200 && deliver("issues", "{}").status == 204
        @test deliver("push", "payload=%7B%7D").status == 400       # sent as a form, not JSON
        r = deliver("push", push)
        @test r.status == 202 && JSON.parse(String(r.body))["fetching"] == [id]
        @test K.take_pushed!() == [id] && isempty(K.take_pushed!())
        @test deliver("delete", JSON.json(Dict("repository" => Dict("full_name" => "carl/other")))).status == 202 && isempty(K.take_pushed!())
        # A loop waiting for its next turn is woken by a push.
        t0 = time()
        waited = Threads.@spawn K.pause(30; wake = () -> length(K.PUSHED) > 0)
        deliver("push", push)
        wait(waited)
        @test time() - t0 < 10
    finally
        K.SHARED_MODE[] = false
        empty!(K.PUSHED)
        close(kb)
    end
    # Without a secret there is no such address.
    kb = open_kb(temp_config(; shared = shared_config(), layers = Layer[]))
    try
        @test K.respond_shared(kb, HTTP.Request("POST", "/hooks/github", ["X-GitHub-Event" => "push"], "{}")).status == 404
    finally
        close(kb)
    end
end
