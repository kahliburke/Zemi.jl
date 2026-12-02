# Files on projects and tasks: attached, kept, uploaded from elsewhere, and opened by agents.
# Each testset is a statement of the file (see runtests.jl).

@zset "attached files" begin
    kb = open_kb(temp_config(layers = Layer[]))
    me = K.person("Rowan")
    png = UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3]
    m = K.add_media!(kb, png, "../My Plot (final).png"; by = "Rowan")
    @test m.name == "My-Plot-final-.png" || m.name == "My-Plot-final.png"
    @test m.type == "image/png" && m.size == length(png) && m.address == "media/$(m.hash)/$(m.name)"
    @test isfile(K.media_path(kb.config, m.hash))
    @test K.add_media!(kb, png, "again.png"; by = "Bea").hash == m.hash && K.media_file(kb, m.hash).added_by == "Rowan"   # kept once
    @test_throws "empty" K.add_media!(kb, UInt8[], "x.png"; by = "Rowan")
    @test K.media_type("run.jl") == "text/plain; charset=utf-8" && K.media_type("clip.MP4") == "video/mp4" && K.media_type("x.bin") == "application/octet-stream"
    @test K.media_name("") == "file" && K.media_name("a/b\\c d.txt") == "c-d.txt"
    # Served with its type, kept for good, and pages run sandboxed; what a browser does not show, as a download.
    r = K.media_response(kb, m.hash, m.name)
    @test r.status == 200 && K.HTTP.header(r, "Content-Type") == "image/png" && occursin("immutable", K.HTTP.header(r, "Cache-Control")) && r.body == png
    page = K.add_media!(kb, Vector{UInt8}("<script>alert(1)</script>"), "page.html"; by = "Rowan")
    @test K.HTTP.header(K.media_response(kb, page.hash, page.name), "Content-Security-Policy") == "sandbox"
    blob = K.add_media!(kb, UInt8[1, 2, 3], "data.bin"; by = "Rowan")
    @test startswith(K.HTTP.header(K.media_response(kb, blob.hash, blob.name), "Content-Disposition"), "attachment")
    @test K.media_response(kb, "nope", "x").status == 404 && K.media_response(kb, "0"^64, "x").status == 404
    # Through the API: the bytes as the body, the name a parameter.
    up = K.handle(kb, K.HTTP.Request("POST", "/api/media?name=notes.txt", ["Content-Type" => "text/plain"], "Some notes."))
    got = K.JSON.parse(String(up.body))
    @test up.status == 200 && got["type"] == "text/plain; charset=utf-8" && startswith(got["address"], "media/")
    back = K.handle(kb, K.HTTP.Request("GET", "/api/" * got["address"]))
    @test back.status == 200 && String(back.body) == "Some notes."
    download = K.handle(kb, K.HTTP.Request("GET", "/api/" * got["address"] * "?download=1"))
    @test download.status == 200 && String(download.body) == "Some notes."
    @test K.HTTP.header(download, "Content-Disposition") == "attachment; filename=\"notes.txt\""
    # Swept when nothing refers to it any more, after a grace period.
    K.create_project!(kb, "Media"; key = "MD", by = me)
    K.create_task!(kb, "MD", "Plot"; body = "The plot: ![plot]($(m.address))", by = me)
    later = K.Dates.now(K.Dates.UTC) + K.Dates.Day(8)
    @test K.media_in_use(kb) == Set([m.hash])
    # A finding's figure, and a result it rests on, are in use too.
    f = K.create_finding!(kb, "MD", "The page renders"; body = "See ![page]($(page.address))", by = me)
    K.add_evidence!(kb, f; kind = "result", target = got["address"], by = me)
    @test K.media_in_use(kb) == Set([m.hash, page.hash, got["address"][7:70]])
    @test K.sweep_media!(kb; now = K.Dates.now(K.Dates.UTC)) == 0                         # all still within the grace period
    @test K.sweep_media!(kb; now = later) == 1 && K.media_file(kb, m.hash) !== nothing && K.media_file(kb, blob.hash) === nothing
    @test !isfile(K.media_path(kb.config, blob.hash))
    # A file a comment on a finding shows is in use too.
    noted = K.add_media!(kb, Vector{UInt8}("A fit."), "fit.txt"; by = "Rowan")
    K.comment_finding!(kb, f, "The fit: [fit]($(noted.address))"; by = me)
    @test noted.hash in K.media_in_use(kb)
    big = K.Config(; data_dir = kb.config.data_dir, media_max_mb = 0)
    @test_throws "at most 0 MB" K.add_media!(K.KB(big, kb.db, kb.lock), UInt8[1], "x.png"; by = "Rowan")
    # With a backup: the files attached before it are caught up, each new one is copied as it is
    # attached, a file lost from disk comes back from it, and a swept file's copy goes too.
    dir = mktempdir()
    bk = K.KB(K.with_config(kb.config; media_backup = K.StoreConfig(; store = "dir:$dir")), kb.db, kb.lock)
    store = K.DirStore(dir)
    @test K.sync_media_backup!(bk) == (; uploaded = 4, restored = 0, lost = 0)
    @test K.sync_media_backup!(bk) == (; uploaded = 0, restored = 0, lost = 0)
    fresh = K.add_media!(bk, Vector{UInt8}("fresh"), "fresh.txt"; by = "Rowan")
    t0 = time()
    while !K.has_object(store, K.media_key(fresh.hash)) && time() - t0 < 10
        sleep(0.05)
    end
    @test K.has_object(store, K.media_key(fresh.hash))
    rm(K.media_path(bk.config, m.hash))
    r = K.media_response(bk, m.hash, m.name)                                            # restored as it is served
    @test r.status == 200 && r.body == png && isfile(K.media_path(bk.config, m.hash))
    rm(K.media_path(bk.config, page.hash))
    @test K.sync_media_backup!(bk) == (; uploaded = 0, restored = 1, lost = 0) && isfile(K.media_path(bk.config, page.hash))
    # A copy that does not match its hash is not taken.
    write(joinpath(dir, K.media_key(page.hash)), "changed")
    rm(K.media_path(bk.config, page.hash))
    @test !K.restore_media!(bk, page.hash) && K.sync_media_backup!(bk).lost == 1
    @test K.sweep_media!(bk; now = later) == 1 && !K.has_object(store, K.media_key(fresh.hash))
    @test K.has_object(store, K.media_key(m.hash))                                     # in use, so kept
    # Configured as [media.backup], in the form [dataset] names its store.
    cfg = joinpath(mktempdir(), "config.toml")
    write(cfg, "data_dir = \"$(kb.config.data_dir)\"\n[media.backup]\nstore = \"s3\"\nendpoint = \"https://r2.example\"\nbucket = \"kb-files\"\ncredentials = \"~/keys/files\"\n")
    c = K.load_config(cfg)
    @test c.media_backup.bucket == "kb-files" && c.media_backup.credentials == joinpath(homedir(), "keys/files")
    @test_throws "[media.backup] credentials" K.media_backup(c)
    # Files and folders named relative to the config are in its folder, wherever it is started from.
    home = mktempdir()
    rel = joinpath(home, "kb.toml")
    write(rel, "data_dir = \"data\"\nbase_set = \"base.zip\"\n[dataset]\nrole = \"none\"\nstore = \"dir:dataset\"\n" *
               "[media.backup]\nstore = \"dir:backup\"\n[shared.github_app]\nclient_id = \"Iv1\"\nprivate_key = \"app.pem\"\n")
    rc = cd(() -> K.load_config(rel), mktempdir())
    @test rc.data_dir == joinpath(home, "data") && rc.base_set == joinpath(home, "base.zip")
    @test rc.dataset.store == "dir:" * joinpath(home, "dataset") && rc.media_backup.store == "dir:" * joinpath(home, "backup")
    @test rc.shared.github_app.private_key == joinpath(home, "app.pem")
end

@zset "files kept on a project" begin
    kb = open_kb(temp_config(layers = Layer[]))
    try
        by = K.person("Rowan")
        K.create_project!(kb, "Corals"; key = "CO", by)
        K.create_project!(kb, "Tides"; key = "TI", by)
        task = K.create_task!(kb, "CO", "Survey"; by)
        upload(ref, project, name, bytes; post = true) = K.receive_upload!(kb,
            K.upload_link!(ref, project; name, by, post), Vector{UInt8}(bytes))
        m = upload("CO", "CO", "survey.md", "# Survey")
        @test m.note == 0
        upload("CO", "CO", "survey.md", "# Survey"; post = false)
        t = upload(task, "CO", "task.txt", "Task attachment")
        @test t.note > 0
        # An editor's upload is staged until referenced. Neither it nor the task attachment
        # is an explicit file on the project board.
        staged = K.add_media!(kb, UInt8[1], "draft.txt"; by = by.name, project = "CO")
        board = K.handle(kb, K.HTTP.Request("GET", "/api/projects/CO"))
        @test board.status == 200 && only(K.JSON.parse(String(board.body))["files"])["address"] == m.address
        @test isempty(K.project_files(kb, "TI"))
        outsider = K.Caller(nothing, "Other", "", Set(["tasks.view"]), :token, nothing, Set(["TI"]))
        @test K.handle(kb, K.HTTP.Request("GET", "/api/projects/CO"), outsider).status in (403, 404)
        pin(key, address) = K.handle(kb, K.HTTP.Request("POST", "/api/projects/$key/files", [], K.JSON.json((; address))))
        @test pin("TI", t.address).status == 404
        @test pin("CO", t.address).status == 200 && length(K.project_files(kb, "CO")) == 2
        @test pin("CO", t.address).status == 200 && length(K.project_files(kb, "CO")) == 2
        # The web upload uses the same retention rule. Identical bytes in two projects can have different names.
        kept = K.handle(kb, K.HTTP.Request("POST", "/api/media?project=TI&name=tides.md&keep=1", [], "# Survey"))
        @test kept.status == 200 && only(K.project_files(kb, "TI")).name == "tides.md"
        later = K.Dates.now(K.Dates.UTC) + K.Dates.Day(8)
        @test K.sweep_media!(kb; now = later) == 1 && K.media_file(kb, staged.hash) === nothing
        @test isfile(K.media_path(kb.config, m.hash)) && isfile(K.media_path(kb.config, t.hash))
        K.delete_project!(kb, "CO")
        K.sweep_media!(kb; now = later)
        @test K.media_file(kb, m.hash) !== nothing
        K.delete_project!(kb, "TI")
        K.sweep_media!(kb; now = later)
        @test K.media_file(kb, m.hash) === nothing
    finally
        close(kb)
    end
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

@zset "agents attach files to tasks by path here, by their bytes, or by an upload's reference" begin
    # Local paths in Markdown: kept and linked by address for an agent here, refused for one elsewhere
    # (which cannot be read here) naming the upload tool; links to the site's pages are left alone.
    kb, R, me, bot = for_rowan()
    root, id, plan = demo_project!(kb, me, bot)
    t = K.create_task!(kb, "DM", "Scan it"; status = "in_progress", by = me)
    file = tempname() * ".png"
    write(file, UInt8[0x89, 0x50, 0x4e, 0x47, 1, 2, 3])
    with_tools(kb) do tools, as_ada, as_bea
        @test occursin("(note ", tools["task_attach"](t; path = file, caption = "The scan"))
        @test startswith(last(K.task(kb, t).activity).text, "The scan\n\n![The scan](media/")
        @test startswith(as_ada(() -> tools["task_attach"](t; path = file)), "⛔ A path is read on the knowledge base's machine")
        @test startswith(as_ada(() -> tools["task_attach"](t; data = K.base64encode(UInt8[5, 6]), name = "data.csv")), "Attached data.csv")
        @test occursin("[data.csv](media/", last(K.task(kb, t).activity).text)
        @test startswith(as_ada(() -> tools["task_attach"](t; data = "eA==")), "⛔ Name the file")
        tools["task_note"](t, "Here: ![p]($file) and [site](/kb/index.html)")
        here = last(K.task(kb, t).activity).text
        @test occursin("![p](media/", here) && occursin("[site](/kb/index.html)", here)
        refused = as_ada(() -> tools["task_note"](t, "Mine: ![p]($file)"))
        @test startswith(refused, "⛔") && occursin("media_upload", refused) && !occursin("Mine:", last(K.task(kb, t).activity).text)
        @test startswith(tools["task_note"](t, "Gone: ![p](/tmp/no-such-figure.png)"), "⛔ No file /tmp/no-such-figure.png")
        # A file uploaded from elsewhere is attached by its reference; one the caller may not have (of no
        # project they see, attached by someone else) is not there for them.
        a = K.add_media!(kb, UInt8[0x89, 0x50, 0x4e, 0x47, 9], "wave.png"; by = "Claude for Ada", project = "DM")
        @test startswith(as_ada(() -> tools["task_attach"](t; media = a.address, caption = "The wave")), "Attached wave.png")
        hidden = K.add_media!(kb, UInt8[0x89, 0x50, 0x4e, 0x47, 10], "hidden.png"; by = "someone")
        @test startswith(as_ada(() -> tools["task_attach"](t; media = hidden.address)), "⛔ No file")
        @test isempty(K.query(kb, "SELECT 1 FROM media_projects WHERE hash = ?", (hidden.hash,)))
        @test occursin("![The wave]($(a.address))", last(K.task(kb, t).activity).text)
        @test startswith(as_ada(() -> tools["task_attach"](t; media = "media/$("0"^64)/x.png")), "⛔ No file")
        # The upload's link is the service's, or where this process serves the knowledge base.
        K.SERVED_AT[] = "http://localhost:8123"
        link = try as_ada(() -> tools["media_upload"](t; name = "fig.png")) finally K.SERVED_AT[] = "" end
        @test occursin("curl -sS -T fig.png \"http", link)
        # Reading a task shows the agent its images, after the text; one with none is text alone.
        seen = tools["task"](t)
        @test seen != mcp_text(seen) && occursin("\"mimeType\":\"image/png\"", seen)
        @test tools["task"](plan) == mcp_text(tools["task"](plan))
    end
    close(kb)
end

@zset "a task lists the files it has besides its images, and `media` opens each" begin
    # A PDF's text and a page drawn, a text file's text, an SVG drawn; not one the caller may not have.
    kb, R, me, bot = for_rowan()
    demo_project!(kb, me, bot)
    K.create_project!(kb, "Plain"; key = "PL", by = me)
    t = K.create_task!(kb, "DM", "Read the gauges"; status = "in_progress", by = me)
    pdf = K.add_media!(kb, test_pdf("Tide gauge readings.", "Second page."), "scan.pdf"; by = "Ada", project = "DM")
    csv = K.add_media!(kb, Vector{UInt8}("depth,temp\n1,12.5\n"), "readings.csv"; by = "Ada", project = "DM")
    svg = K.add_media!(kb, Vector{UInt8}("<svg xmlns='http://www.w3.org/2000/svg' width='40' height='20'><rect width='40' height='20' fill='red'/></svg>"),
                       "box.svg"; by = "Ada", project = "DM")
    hidden = K.add_media!(kb, UInt8[0x89, 0x50, 0x4e, 0x47, 10], "hidden.png"; by = "someone")
    # Reusing these bytes keeps the first upload time on the file and in both tool outputs.
    first_upload = "2026-01-07T23:55:04Z"
    K.execute!(kb, "UPDATE media SET added_at = ? WHERE hash = ?", (first_upload, csv.hash))
    reused = K.add_media!(kb, Vector{UInt8}("depth,temp\n1,12.5\n"), "copy.csv"; by = "Rowan", project = "PL")
    @test reused.hash == csv.hash
    with_tools(kb) do tools, as_ada, as_bea
        tools["task_note"](t, "The readings: [scan]($(pdf.address)) and [table]($(csv.address))")
        listed = mcp_text(tools["task"](t))
        @test occursin("## Files attached, not shown here", listed) && occursin("`$(pdf.address)`: a PDF", listed) &&
              occursin("media(\"$(pdf.address)\")", listed) && occursin("`$(csv.address)`: text", listed)
        @test occursin("first uploaded $first_upload", only(filter(line -> startswith(line, "- `$(csv.address)`"), split(listed, '\n'))))
        @test occursin("first uploaded $first_upload by Ada", tools["media"](reused.address))
        opened = tools["media"](pdf.address)
        @test occursin("Tide gauge readings.", mcp_text(opened)) && occursin("2 pages", mcp_text(opened)) && occursin("\"mimeType\":\"image/png\"", opened)
        second = tools["media"](pdf.address; page = 2)
        @test occursin("Page 2 of 2", mcp_text(second)) && occursin("Second page.", mcp_text(second)) && !occursin("Tide gauge", mcp_text(second))
        @test startswith(tools["media"](pdf.address; page = 3), "⛔ scan.pdf has no page 3")
        @test occursin("depth,temp\n1,12.5", tools["media"](csv.address))
        @test occursin("\"mimeType\":\"image/png\"", tools["media"](svg.address))
        @test startswith(as_ada(() -> tools["media"](hidden.address)), "⛔ No file")
        @test startswith(tools["media"]("scan.pdf"), "⛔ A file is named media/")
    end
    close(kb)
end
