@zset "fork a project between two instances over TLS" begin
    H = K.HTTP
    source = open_kb(temp_config(shared=shared_config()))
    target = open_kb(temp_config(shared=shared_config()))
    function admin(db)
        K.ensure_roles!(db)
        id = K.sign_in!(db, db.config.shared, "Campus", "boss"; email="boss@example.org", verified=true)
        session = K.start_session!(db, id, db.config.shared)
        return id, ["Cookie" => "$(K.SESSION_COOKIE)=$session", "X-Zemi" => "1"]
    end
    uid, sh = admin(source)
    tid, th = admin(target)
    post(db, headers, path, body=Dict()) = K.respond_shared(db, H.Request("POST", path, headers, K.JSON.json(body)))
    fern = K.person("Fern"; id="boss@example.org")
    for key in ("LAKE", "MOSS")
        K.create_project!(source, key; key, by=fern, owner=uid)
    end
    K.create_project!(target, "Local"; key="MOSS", by=fern, owner=tid)
    K.create_task!(target, "MOSS", "Unrelated"; by=fern)
    r = K.create_task!(source, "LAKE", "Field notes"; by=fern)
    K.execute!(source, "UPDATE projects SET next_number = 10 WHERE key = 'LAKE'")
    K.create_milestone!(source, "LAKE", "Sampling")
    K.set_active_milestone!(source, "LAKE", "Sampling")
    child = K.create_task!(source, "LAKE", "Analysis"; parent=r, milestone="Sampling", by=fern)
    @test child == "LAKE-10"
    png = UInt8[0x89, 0x50, 0x4e, 0x47, 0, 0xff]
    pic = K.add_media!(source, png, "sample.png"; by="Fern", project="LAKE")
    md = K.add_media!(source, Vector{UInt8}(codeunits("# Sampling\n")), "notes.md"; project="LAKE", by="Fern",
                      keep=true)
    q = K.note_task!(source, r, "See $(pic.address)"; kind="question", by=fern)
    K.edit_note!(source, r, q, "Measurements?"; by=fern)
    a = K.note_task!(source, r, "Confirmed"; reply_to=q, by=fern)
    K.execute!(source, "INSERT INTO task_links VALUES (?, 'blocks','MOSS-1','Related experiment')",
               (K.task_ref(source, r),))
    K.create_finding!(source, "LAKE", "A result"; task=child, evidence=[(; kind="result", target=pic.address)], by=fern)
    notebook = K.content_path(source.config,"notebooks","measurements.jl")
    mkpath(dirname(notebook))
    write(notebook,"# Synthetic field measurements")
    K.add_evidence!(source,"LAKE-F1"; kind="notebook", target="notebooks/measurements.jl", by=fern)
    write(notebook,"# Updated synthetic field measurements")
    @test K.check_findings!(source) == 1
    comment = K.comment_finding!(source,"LAKE-F1","First observation"; by=fern)
    K.edit_finding_comment!(source,"LAKE-F1",comment,"Revised observation"; by=fern)
    K.update_finding!(source, "LAKE-F1"; body="Documented observation", by=fern)
    K.execute!(source, """INSERT INTO library (project_id,kind,target,why,status,added_by,added_at)
          VALUES (?, 'paper', '2401.00001','Compare the readings','proposed','Fern','2025-01-03')""",
               (K.project_id(source, "LAKE"),))
    K.execute!(source,
               "INSERT INTO papers (doc_id,title,kind,added_at) VALUES ('code-fixture','Fixture repository','codebase','2025-01-03')")
    K.execute!(source,
               "INSERT INTO project_codebases (project_id,codebase_id,position,added_by,added_at) VALUES (?,?,0,'Fern','2025-01-03')",
               (K.project_id(source, "LAKE"), K.paper_id(source, "code-fixture")))
    staged = K.add_media!(source, UInt8[0x03], "unused.bin"; by="Fern", project="LAKE")
    issue = "/api/projects/LAKE/stream-grants"
    files_token = K.JSON.parse(post(source, sh, issue).body)["token"]
    grant = K.JSON.parse(post(source, sh, issue, Dict("contents"=>"project")).body)["token"]
    srcget(path, token) = K.respond_shared(source,
                                           H.Request("GET", "/federation/v1/projects/LAKE/$path",
                                                     ["Authorization"=>"Bearer $token"]))
    @test srcget("manifest", files_token).status == 403
    @test srcget("objects/$(staged.hash)", grant).status == 404
    mktempdir() do dir
        key, crt = joinpath(dir, "key"), joinpath(dir, "cert")
        run(pipeline(`openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost -addext subjectAltName=IP:127.0.0.1 -keyout $key -out $crt`;
                     stderr=devnull))
        corrupt = Ref(false)
        serve(req) = corrupt[] && endswith(req.target, "/objects/$(pic.hash)") ? H.Response(200, reverse(png)) :
                     K.respond_shared(source, req)
        server = H.serve!(serve,
                          H.TLS.listen("tcp", "127.0.0.1:0",
                                       H.TLS.Config(cert_file=crt, key_file=key, verify_peer=false)))
        client = H.Client(transport=H.Transport(tls_config=H.TLS.Config(ca_file=crt)))
        try
            origin = "https://127.0.0.1:$(H.port(server))"
            store = K.ProjectFileStore(origin, "LAKE", grant)
            import_grant = K.JSON.parse(post(target, th, "/api/federation/import-grants",
                                             Dict("project"=>"LAKE", "origin"=>origin)).body)["token"]
            accounts = K.scalar(target, "SELECT count(*) FROM users")
            corrupt[] = true
            @test_throws ErrorException K.pull_project!(target, store, import_grant; client)
            @test ismissing(K.scalar(target, "SELECT id FROM projects WHERE key='LAKE'"))
            @test !isfile(K.media_path(target.config, pic.hash))
            corrupt[] = false
            # An invalid structural reference also rolls back the project, all members and child rows.
            broken = K.JSON.parse(K.fork_json(K.fork_snapshot(source, "LAKE")))
            broken["records"]["tasks"][1]["parent"] = 100
            @test_throws KeyError K.transaction(() -> K.fork_apply!(target, broken, tid), target)
            @test ismissing(K.scalar(target, "SELECT id FROM projects WHERE key='LAKE'"))
            associated = K.fork_records(source, "LAKE"; emails=true)
            push!(associated["task_events"],
                  merge(copy(first(associated["task_events"])),
                        Dict("by_person"=>"absent@example.org", "who"=>"Brook")))
            K.fork_identities!(target, associated; emails=true)
            @test any(e -> e["by_person"] == "boss@example.org", associated["task_events"])
            @test last(associated["task_events"])["by_person"] == "" &&
                  last(associated["task_events"])["who"] == "Brook"
            # Exercise the destination service boundary as well. Only its grant chooses the source.
            tls = H.TLS.listen("tcp", "127.0.0.1:0", H.TLS.Config(cert_file=crt, key_file=key, verify_peer=false))
            scheduled = String[]
            schedule(db, key) = (push!(scheduled, key); "fixture-job")
            receive(db,req) = K.fork_import_response(db,req; client, schedule)
            receiver = H.serve!(req -> K.respond_service(target,req; shared=true, import_project=receive), tls)
            try
                result = H.post("https://127.0.0.1:$(H.port(receiver))/federation/v1/import",
                                ["Authorization"=>"Bearer $import_grant"], K.JSON.json((; source_token=grant)); client)
                @test result.status == 200 && K.JSON.parse(result.body)["created"]
                @test H.header(result,"Cache-Control") == "private, no-store"
                @test scheduled == ["LAKE"] && K.JSON.parse(result.body)["reading_job"] == "fixture-job"
            finally
                close(receiver)
            end
            @test !K.pull_project!(target, store, import_grant; client).created
            report = K.verify_project_fork(target, store; client)
            @test report.matches && report.numbers_match && report.media_match && report.source_counts == report.local_counts
            @test K.task(target, child).parent == r
            @test isempty(K.task(target, "MOSS-1").blocked_by)
            @test any(l -> l.target == origin * "/projects#MOSS-1", K.task(target, r).links)
            @test only(e for e in K.task(target, r).activity if e.id == a).reply_to == q
            @test K.note_history(target, r, q) == K.note_history(source, r, q)
            @test read(K.media_path(target.config, pic.hash)) == png
            @test only(K.project_files(target, "LAKE")).address == md.address
            @test read(K.media_path(target.config, md.hash)) == read(K.media_path(source.config, md.hash))
            write(K.media_path(target.config, pic.hash), reverse(png))
            damaged = K.verify_project_fork(target, store; client)
            @test !damaged.matches && !damaged.media_match && damaged.numbers_match
            write(K.media_path(target.config, pic.hash), png)
            @test K.scalar(target, "SELECT status FROM library WHERE target = '2401.00001'") == "proposed"
            @test K.scalar(target, "SELECT count(*) FROM finding_evidence") == 3
            @test K.scalar(target,"SELECT earlier FROM finding_comments") == K.scalar(source,"SELECT earlier FROM finding_comments")
            @test K.check_findings!(target) == 1
            @test K.finding(target,"LAKE-F1").recheck == K.finding(source,"LAKE-F1").recheck
            @test K.scalar(target, "SELECT count(*) FROM finding_versions") == 1
            @test any(item -> item.target == "code-fixture", K.library(target, "LAKE"))
            @test isempty(K.project_codebases(target, "LAKE"))
            @test only(p for p in K.projects(target) if p.key=="LAKE").active_milestone == "Sampling"
            @test K.scalar(target, "SELECT count(*) FROM users") == accounts
            @test K.scalar(target, "SELECT by_person FROM task_events WHERE number=? AND task_id=?",
                           (q, K.task_ref(target, r))) == ""
            @test !isfile(K.media_path(target.config, staged.hash))
            @test K.fork_provenance(target, "LAKE").origin == origin
            collected = String[]
            K.read_fork_papers!(target, "LAKE"; ingest=(db, ids)->append!(collected, ids))
            @test collected == ["2401.00001"]
            @test K.respond_shared(target, H.Request("POST", "/federation/v1/import")).status == 401
            local_grant = K.JSON.parse(post(target, th, "/api/federation/import-grants",
                                            Dict("project"=>"MOSS", "origin"=>origin)).body)["token"]
            @test_throws K.Refusal K.pull_project!(target, store, local_grant; client)
            @test_throws K.Refusal K.check_fork_destination(target, K.ProjectFileStore(origin, "MOSS", grant),
                                                            local_grant)
            K.keep_finding!(target,"LAKE-F1"; by=fern)
            @test K.check_findings!(target) == 0
            K.note_task!(target, r, "Local follow-up"; by=fern)
            @test !K.verify_project_fork(target, store; client).matches
            @test !K.pull_project!(target, store, import_grant; client).created
            K.note_task!(source, r, "Source follow-up"; by=fern)
            @test_throws K.Refusal K.pull_project!(target, store, import_grant; client)
            @test all(e -> e.text != "Source follow-up", K.task(target, r).activity)
            listing = K.respond_shared(target, H.Request("GET", "/api/federation/import-grants", th))
            listing_text = String(listing.body)
            @test listing.status == 200 && !occursin(import_grant, listing_text)
            gid = only(g["id"] for g in K.JSON.parse(listing_text) if g["project"] == "LAKE")
            @test post(target, th, "/api/federation/import-grants/$gid/revoke").status == 200
            @test_throws K.Refusal K.pull_project!(target, store, import_grant; client)
        finally
            close(client)
            close(server)
        end
    end
    close(source)
    close(target)
end
