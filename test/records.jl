# Records and resources, their sources, uploads and who may see them.
# Each testset is a statement of the file (see runtests.jl).

@zset "records" begin
    HTTP, JSON = K.HTTP, K.JSON
    prompts = String[]
    port = 18000 + rand(0:999)
    # A stand-in summarizer that keeps what it is asked.
    server = HTTP.serve!("127.0.0.1", port) do req
        body = JSON.parse(String(req.body))
        push!(prompts, body["messages"][1]["content"] * "\n" * body["messages"][2]["content"])
        reply = occursin("Summaries of its parts:", prompts[end]) ?
                "Rowan reported the pump held.\nDecided: rerun it\nOpen: the seal\nActions: Bea: rerun\nTouched: none\nTopics: pumps, seals" :
                "Rowan reported a pressure."
        HTTP.Response(200, JSON.json(Dict("choices" => [Dict("message" => Dict("content" => reply))])))
    end
    s = Summarizer(; name = "fake", url = "http://127.0.0.1:$port", model = "fake-model")
    kb = open_kb(temp_config(summarizers = [s], summarizer = "fake", code_summarizer = "fake", judge = "fake", layers = Layer[]))
    try
        png = tempname() * ".png"
        K.PNGFiles.save(png, fill(K.RGB{K.N0f8}(0.2, 0.4, 0.6), 20, 30))
        K.create_project!(kb, "Pumps"; key = "PU", owner = nothing, by = K.person("Ada"))
        K.create_project!(kb, "Seals"; key = "SE", owner = nothing, by = K.person("Bea"))
        long = repeat("Rowan reported that the pump held three bar through the morning run. ", 6)
        meeting(; kw...) = (; key = "2026-10-02 pump test", title = "Pump test review", date = "2026-10-02T14:00",
                              people = ["Ada", "Rowan", "Bea"],
                              sections = ["Results" => "$long\n\n![](screen-1)\n\n## Next\n\nBea will rerun it.",
                                          (heading = "Open", text = "Whether the seal lasts.")],
                              figures = [(; name = "screen-1", caption = "Pressure over time", image = png)],
                              transcript = [(; speaker = "Rowan", start = 0, stop = 4.5, text = "It held three bar.")],
                              projects = ["PU"], kw...)

        # What a source hands in is checked before anything is written.
        @test_throws "needs a title" put_record!(kb, "notes", meeting(title = " "))
        @test_throws "ISO 8601" put_record!(kb, "notes", meeting(date = "next Tuesday"))
        @test_throws "No such day" put_record!(kb, "notes", meeting(date = "2026-02-30"))
        @test_throws "not a PNG, JPEG or WebP" put_record!(kb, "notes", meeting(figures = [(; name = "x", caption = "", image = b"GIF89a....")]))
        @test_throws "same name" put_record!(kb, "notes", meeting(figures = [(; name = "x", caption = "", image = png),
                                                                             (; name = "x", caption = "", image = png)]))
        @test_throws "later one" put_record!(kb, "notes", meeting(transcript = [(; speaker = "Ada", start = 5, stop = 1, text = "")]))
        @test_throws "a section" put_record!(kb, "notes", meeting(sections = []))
        @test_throws "access" put_record!(kb, "notes", meeting(access = "everyone"))
        @test_throws "lower case" put_record!(kb, "Notes!", meeting())
        @test_throws "No project XX" put_record!(kb, "notes", meeting(projects = ["XX"]))
        @test isempty(K.query(kb, "SELECT 1 FROM papers"))

        # The same source and key always name one record; an id is made safe and short.
        @test K.record_id("notes", "2026-10-02") == "rec-notes-2026-10-02"
        @test K.record_id("notes", "Pump Test") == K.record_id("notes", "Pump Test") != K.record_id("notes", "pump-test")
        @test length(K.record_id("notes", "a"^300)) <= K.RECORD_ID_MAX && K.record_id("notes", "a"^300) != K.record_id("notes", "a"^299)
        id, changed = put_record!(kb, "notes", meeting(); read = false)
        @test changed && K.document_kind(id) === K.RECORD && id == K.record_id("notes", "2026-10-02 pump test")
        @test put_record!(kb, "notes", meeting(); read = false) == (id, false)          # unchanged: skipped
        p = K.paper_row(kb, id)
        @test p.kind == "record" && p.access == "projects" && K.json_list(p.authors) == ["Ada", "Rowan", "Bea"] && p.published == "2026-10-02"
        @test occursin("2 October 2026, with Ada, Rowan and Bea", p.abstract)
        r = K.record_row(kb, id)
        @test r.source == "notes" && r.key == "2026-10-02 pump test" && r.happened == "2026-10-02T14:00:00" && r.label == "From notes"
        @test K.document_projects(kb, id) == ["PU"] && isfile(K.record_file(kb.config, id))
        @test only(K.mentions(kb, id)).source == "notes"
        # Its figure is its own, a WebP image, captioned.
        @test only(K.paper_figures(kb, id)) == (; kind = "figure", number = 1, label = "screen-1", caption = "Pressure over time", file = "fig-1.webp")
        @test readdir(K.figures_dir(kb.config, id)) == ["fig-1.webp"] && K.image_size(joinpath(K.figures_dir(kb.config, id), "fig-1.webp")) == (30, 20)

        # Read, it is sections, blocks and passages, its figure placed where its text places it, its
        # transcript last; the reader's version is stored, so sync has nothing to read again.
        @test K.read_record!(kb, id) && !K.read_record!(kb, id)
        pid = K.paper_id(kb, id)
        @test [(x.title, x.path, x.level) for x in K.query(kb, "SELECT title, path, level FROM sections WHERE paper_id = ? ORDER BY ord", (pid,))] ==
              [("Results", "Results", 1), ("Next", "Results › Next", 3), ("Open", "Open", 1), ("Transcript", "Transcript", 1)]
        blocks = K.query(kb, "SELECT section, kind, text, x0, x1 FROM blocks WHERE paper_id = ? AND kind != 'heading' ORDER BY ord", (pid,))
        @test [(b.section, b.kind) for b in blocks] == [(1, "paragraph"), (1, "caption"), (2, "paragraph"), (3, "paragraph"), (4, "paragraph")]
        @test blocks[2].text == "Pressure over time" && blocks[5].text == "Rowan: It held three bar." && blocks[5].x1 == 4.5
        @test !isempty(K.query(kb, "SELECT 1 FROM chunks WHERE paper_id = ?", (pid,)))
        @test K.query(kb, "SELECT parser_version FROM parses WHERE paper_id = ?", (pid,))[1].parser_version == K.PARSER_VERSION
        @test !any(t -> t.id == id && occursin("parsed", t.reason), sync_plan(kb))
        @test !any(t -> t.id == id && t.action == :classify, sync_plan(kb))                    # records are not classified
        @test_throws "not classified" K.classify!(kb, id)

        # Summarized with a record's prompts: what was said, by whom, and not as established.
        @test summarize_paper!(kb, s, id) >= 2
        @test all(x -> occursin("records of a research group's own discussions", x), prompts)
        @test any(x -> occursin("Attribute each claim", x) && occursin("Part: Results", x), prompts)
        @test any(x -> occursin("Decided:", x) && occursin("2 October 2026, with Ada, Rowan and Bea", x), prompts)
        # Agents are told what it is wherever they are given it.
        @test occursin("record of the group's own work, from 2 October 2026 (From notes), with Ada, Rowan and Bea",
                       K.record_note(kb, id))
        @test occursin("not as established", K.document_note(kb, id)) && K.document_note(kb, "2609.00001") == ""

        # Its people reordered and its label changed alone, it is written in place: not read again, its
        # summaries kept, its opening line saying who and how.
        n = K.scalar(kb, "SELECT count(*) FROM summaries WHERE paper_id = ?", (pid,))
        @test put_record!(kb, "notes", meeting(people = ["Bea", "Ada", "Rowan"], label = "Notes kept by hand"); read = false) == (id, true)
        @test occursin("with Bea, Ada and Rowan. Notes kept by hand.", K.paper_row(kb, id).abstract)
        @test !any(t -> t.id == id && t.action == :ingest, sync_plan(kb)) && !K.read_record!(kb, id)
        @test K.scalar(kb, "SELECT count(*) FROM summaries WHERE paper_id = ?", (pid,)) == n

        # Changed, it is written again and read again, keeping its id and its links; a new project is linked.
        K.link_document!(kb, id, "SE")
        changed_meeting = meeting(sections = ["Results" => "$long Bea disagreed."], figures = [], projects = ["PU"])
        @test put_record!(kb, "notes", changed_meeting; read = false) == (id, true)
        @test K.document_projects(kb, id) == ["PU", "SE"] && K.paper_row(kb, id).access == "projects"
        @test isempty(K.paper_figures(kb, id)) && isempty(readdir(K.figures_dir(kb.config, id)))
        @test occursin("its source changed it", only(t for t in sync_plan(kb) if t.id == id && t.action == :ingest).reason)
        # Queued, the job reading records reads it.
        job = K.queue_reading!(kb, [id])
        wait(job)
        @test job.status == :done && only(job.result).ok && only(job.result).parsed && id in job.ids
        @test occursin("Bea disagreed", K.read_paper(kb, id))
        @test K.READING.job[] === nothing

        # A source's records go with everything made from them.
        other, _ = put_record!(kb, "notes", meeting(key = "another"); read = false)
        K.read_record!(kb, other)
        kept, _ = put_record!(kb, "minutes", meeting(key = "another"); read = false)
        @test other != kept
        @test purge_source!(kb, "notes") == 2
        @test ismissing(K.paper_id(kb, id)) && ismissing(K.paper_id(kb, other)) && !isfile(K.record_file(kb.config, id))
        @test !isdir(K.figures_dir(kb.config, other)) && isempty(K.query(kb, "SELECT 1 FROM records x JOIN papers p ON p.id = x.paper_id WHERE p.doc_id = ?", (id,)))
        @test isempty(K.query(kb, "SELECT 1 FROM chunks WHERE paper_id = ?", (pid,)))
        @test K.document_kind(kept) === K.RECORD && !ismissing(K.paper_id(kb, kept))
        delete_record!(kb, kept)
        @test ismissing(K.paper_id(kb, kept))
        @test_throws "not a record" delete_record!(kb, "2609.00001")
    finally
        close(server)
        close(kb)
    end
end

@zset "resources" begin
    kb = open_kb(temp_config(layers = Layer[]))
    try
        K.create_project!(kb, "Wetlands"; key = "WE", owner = nothing, by = K.person("Ada"))
        dem(; kw...) = K.Resource(; key = "AB12CD34", title = "Copernicus DEM GLO-30", type = "dataset", authors = ["ESA"],
                                     date = "2021", url = "https://example.org/dem", doi = "10.5270/ESA-c5d3d65", note = "Data set, CC BY 4.0",
                                     projects = ["WE"], kw...)
        @test_throws "needs a title" K.put_resource!(kb, "zotero", dem(title = " "))
        @test_throws "No project XX" K.put_resource!(kb, "zotero", dem(projects = ["XX"]))
        @test isempty(K.query(kb, "SELECT 1 FROM papers"))

        # A resource is a document of its own kind, its source's key naming it; unchanged, it is not written again.
        id, changed = K.put_resource!(kb, "zotero", dem())
        @test changed && id == "res-zotero-ab12cd34-" * bytes2hex(K.sha256("zotero\0AB12CD34"))[1:8] && K.is_resource(id)
        @test K.put_resource!(kb, "zotero", dem()) == (id, false)
        p = K.paper_row(kb, id)
        @test p.kind == "resource" && p.title == "Copernicus DEM GLO-30" && p.doi == "10.5270/esa-c5d3d65" && p.abstract == "Data set, CC BY 4.0"
        @test only(K.mentions(kb, id)).source == "zotero" && only(K.mentions(kb, id)).url == "https://example.org/dem"
        @test [(x.target, x.status) for x in K.library(kb, "WE")] == [(id, "kept")]

        # Read, it is one section of what it says about itself, searchable; it is not summarized or classified.
        @test only(K.query(kb, "SELECT title FROM sections WHERE paper_id = ?", (p.id,))).title == "Copernicus DEM GLO-30"
        text = join([r.text for r in K.query(kb, "SELECT text FROM chunks WHERE paper_id = ?", (p.id,))], "\n")
        @test occursin("dataset · ESA · 2021", text) && occursin("CC BY 4.0", text) && occursin("doi:10.5270/esa-c5d3d65", text)
        @test !any(t -> t.id == id, K.sync_plan(kb))
        @test K.document_note(kb, id) == "Resource (dataset) from zotero: title, authors, date and note only, not read in full."
        # What its source changes, it is read again for.
        K.put_resource!(kb, "zotero", dem(note = "Data set, CC BY 4.0; accessed November 2026"); read = false)
        @test only(t for t in K.sync_plan(kb) if t.id == id).reason == "its source changed it"

        # Cited with `@`, it is a paper's kind of source: kept in a library, and evidence for a finding.
        @test only(K.at_references("Elevation from @$id.")) == (; kind = "paper", target = id, label = id)
        @test K.evidence_source("@$id") == (; kind = "paper", target = id, page = 0)
        K.create_project!(kb, "Floods"; key = "FL", owner = nothing, by = K.person("Bea"))
        r, _ = K.put_resource!(kb, "zotero", K.Resource(; key = "EF56", title = "Bali flood facts so far", type = "news", projects = ["FL"],
                                                        container = "Tempo English", url = "https://example.org/floods?id=1_2");
                                proposed = true)
        @test [(x.target, x.status) for x in K.library(kb, "FL")] == [(r, "proposed")]
        # Cited: a news story is an article in its newspaper, its address as it is.
        bib = K.bib_entry(kb, r)
        @test startswith(bib, "@article{$(K.cite_key(kb, r)),") && occursin("journal = {Tempo English}", bib) && occursin("url = {https://example.org/floods?id=1_2}", bib)
        # In prose, as APA has it: a data set described, a work with no authors led by its title.
        @test K.citation(kb, id) == "ESA. (2021). Copernicus DEM GLO-30 [Data set]. https://doi.org/10.5270/esa-c5d3d65"
        @test K.citation(kb, r) == "Bali flood facts so far. (n.d.). Tempo English. https://example.org/floods?id=1_2"
        @test K.apa_name("Rowan A. Hale") == "Hale, R. A." && K.apa_name("Ng, Bea") == "Ng, B." && K.apa_name("World Bank", Set(["World Bank"])) == "World Bank"
        @test K.apa_authors(["Hale, R.", "Ng, B.", "Lee, A."]) == "Hale, R., Ng, B., & Lee, A." && K.apa_authors(["Hale, R.", "et al."]) == "Hale, R., et al."
        @test K.apa_authors(["N$i, A." for i in 1:25]) == join(["N$i, A." for i in 1:19], ", ") * ", … N25, A."
        K.put_resource!(kb, "zotero", K.Resource(; key = "GH78", title = "Rainfall records", type = "data portal", authors = ["Rowan Hale"],
                                                 publisher = "Weather Office", url = "https://example.org/rain", accessed = "2026-11-05"); read = false)
        @test K.citation(kb, K.resource_id("zotero", "GH78")) ==
              "Hale, R. (n.d.). Rainfall records [Data portal]. Weather Office. Retrieved November 5, 2026, from https://example.org/rain"
        K.put_resource!(kb, "zotero", K.Resource(; key = "IJ90", title = "Land cover", type = "dataset", authors = ["Weather Office"],
                                                 organizations = ["Weather Office"], publisher = "Weather Office", date = "2022"); read = false)
        @test K.citation(kb, K.resource_id("zotero", "IJ90")) == "Weather Office. (2022). Land cover [Data set]."

        # On the site: a page of each from its data, and the page listing them, linked from the sidebar.
        site, public = mktempdir(), mktempdir()
        nav = K.write_site(kb, site, public; related = false)
        @test nav.resources == "resources.md" && K.site_from_json(K.site_json(nav)).resources == "resources.md"
        d = K.JSON.parsefile(joinpath(public, "kb-data", "resources", K.page_slug(id) * ".json"))
        @test d["title"] == "Copernicus DEM GLO-30" && d["type"] == "dataset" && d["doi"] == "10.5270/esa-c5d3d65" && d["source"] == "zotero"
        @test d["cite"]["reference"] == "@$id" && startswith(d["cite"]["citation"], "ESA. (2021).") && startswith(d["cite"]["bibtex"], "@misc{$(K.cite_key(kb, id)),")
        @test isfile(joinpath(site, "resources", K.page_slug(id) * ".md")) && K.document_page(id) == "resources/$(K.page_slug(id))"
        @test [x["title"] for x in K.JSON.parsefile(joinpath(public, "resources.json"))] == ["Bali flood facts so far", "Copernicus DEM GLO-30", "Land cover", "Rainfall records"]

        # Its PDF uploaded, a resource becomes a paper: what named it names the paper, and its id leads there.
        me = K.person("Ada")
        t = K.create_task!(kb, "WE", "Map the catchment"; body = "From @$id.", by = me)
        f = K.create_finding!(kb, "WE", "The catchment drains south"; evidence = [(; kind = "paper", target = id)], by = me)
        dir = mktempdir()
        write(joinpath(dir, "dem.txt"), "%%MediaBox 0 0 612 792\n%%Font F1 Helvetica\nBT /F1 10 Tf 72 700 Td (Elevation tiles.) Tj ET\n")
        run(`$MUTOOL create -o $(joinpath(dir, "dem.pdf")) $(joinpath(dir, "dem.txt"))`)
        paper = K.promote_resource!(kb, id, joinpath(dir, "dem.pdf"); by = "Ada")
        q = K.paper_row(kb, paper)
        @test startswith(paper, "doc-") && q.title == "Copernicus DEM GLO-30" && q.doi == "10.5270/esa-c5d3d65" && q.published == "2021"
        @test ismissing(K.paper_id(kb, id)) && K.current_document(kb, id) == paper && K.current_document(kb, paper) == paper
        @test [x.target for x in K.library(kb, "WE")] == [paper]
        @test any(l -> l.kind == "paper" && l.target == paper, K.task(kb, t).links)
        @test only(K.finding(kb, f).evidence).target == paper
        # A mention of its old id still names the paper.
        K.update_task!(kb, t; body = "From @$id, again.", by = me)
        @test count(l -> l.kind == "paper", K.task(kb, t).links) == 1
        @test_throws "No resource" K.promote_resource!(kb, id, joinpath(dir, "dem.pdf"))
        K.write_site(kb, site, public; related = false)
        @test K.JSON.parsefile(joinpath(public, "kb-data", "resources", K.page_slug(id) * ".json")) == Dict("moved" => K.document_page(paper))
    finally
        close(kb)
    end
end

@zset "record sources" begin
    kb = open_kb(temp_config(layers = Layer[], sources = Dict{String,Any}("zz-fake" => Dict{String,Any}("folder" => "/notes", "token" => "file:/nowhere"))))
    saved, stop = K.SOURCES[], Ref(false)
    K.READ_PUT[] = false
    waitfor(f; timeout = 30) = timedwait(f, timeout; pollint = 0.05) == :ok
    try
        K.create_project!(kb, "Pumps"; key = "PU", owner = nothing, by = K.person("Ada"))
        # The registry: a name registered again is replaced; a source for another interface is refused.
        noop(run) = nothing
        n = length(K.SOURCES[])
        record_source!("zz-notes"; label = "Written up by Notetaker", every = 60, poll = noop, api = K.PLUGIN_API)
        s = record_source!("zz-notes"; label = "Written up by Notetaker from recordings", every = K.Dates.Minute(5), poll = noop,
                           api = K.PLUGIN_API)
        @test length(K.SOURCES[]) == n + 1 && K.registered_source("zz-notes") === s
        @test s.every == 300 && s.modes == [:local, :shared] && s.budget == K.DEFAULT_BUDGET && s.plugin == ""
        @test_throws "plugin interface 2, and this Zemi's is 1" record_source!("zz-new"; label = "x", every = 1, poll = noop, api = 2)
        @test_throws "both `poll` and `every`" record_source!("zz-x"; label = "x", poll = noop, api = K.PLUGIN_API)
        @test_throws "both `accepts` and `read`" record_source!("zz-x"; label = "x", read = (r, p) -> nothing, api = K.PLUGIN_API)
        @test_throws "modes" record_source!("zz-x"; label = "x", every = 1, poll = noop, modes = (:cloud,), api = K.PLUGIN_API)
        @test_throws "not pages" record_source!("zz-x"; label = "x", every = 1, poll = noop, budget = (; pages = 3), api = K.PLUGIN_API)
        @test_throws "lower case" record_source!("Notes"; label = "x", every = 1, poll = noop, api = K.PLUGIN_API)
        @test K.registered_source("zz-new") === nothing && K.registered_source("zz-x") === nothing
        # One that neither polls nor reads is handed its records by Zemi (a library's vaults): it never runs.
        fed = record_source!("zz-fed"; label = "Handed in", api = K.PLUGIN_API)
        @test fed.poll === nothing && fed.read === nothing && K.registered_source("zz-fed") === fed
        filter!(x -> x.name != "zz-fed", K.SOURCES[])

        # A run reaches the knowledge base only through its context: its settings and secrets, its state.
        f = tempname(); write(f, "# a comment\ns3cret\n")
        run = K.SourceRun(kb, record_source!("zz-fake"; label = "x", every = 1, poll = noop, api = K.PLUGIN_API))
        @test K.settings(run) == Dict("folder" => "/notes", "token" => "file:/nowhere") && K.upload(run) === nothing
        K.settings(run)["folder"] = "changed"                                  # a copy: the config is not changed
        @test K.settings(run)["folder"] == "/notes"
        @test_throws "no key file" K.secret(run, "token")
        @test_throws "a file: or env: reference" K.secret(run, "folder")
        @test_throws "is not set" K.secret(run, "password")
        kb.config = K.with_config(kb.config; sources = Dict{String,Any}("zz-fake" => Dict{String,Any}("token" => "file:$f")))
        @test K.secret(run, "token") == "s3cret"
        @test isempty(K.state(run))
        K.save_state!(run, Dict("seen" => "m0"))
        @test K.state(run) == Dict("seen" => "m0") && K.source_state(kb, "zz-fake") == Dict("seen" => "m0")
        @test_throws "more than" K.save_state!(run, Dict("x" => "y"^K.SOURCE_STATE_MAX))
        K.save_state!(run, Dict{String,Any}())

        # A stand-in source, run by the scheduler every 0.3 seconds.
        meeting(key; kw...) = (; key, title = "Pump review $key", date = "2026-10-02", sections = ["Notes" => "It held, said $key."],
                                 label = "A paper, honestly", projects = ["PU"], kw...)
        meetings, fail, seen = Ref([meeting("m1")]), Ref(false), Ref{Any}(nothing)
        function poll_fake(run)
            seen[] = K.state(run)
            fail[] && error("the service is down")
            foreach(m -> put!(run, m), meetings[])
            K.save_state!(run, Dict("runs" => get(K.state(run), "runs", 0) + 1))
            K.progress(run, "read $(length(meetings[]))")
        end
        fake = record_source!("zz-fake"; label = "Written up by a stand-in", every = 0.3, poll = poll_fake, budget = (; records = 2),
                              api = K.PLUGIN_API)
        st() = K.source_status(kb, "zz-fake")
        loop = K.follow_sources(kb; tick = 0.05, stop)
        # Records arrive with the source's label, whatever they say, and its name.
        @test waitfor(() -> get(st(), "outcome", "") == "ok")
        id = K.record_id("zz-fake", "m1")
        @test st()["added"] == 1 && st()["trigger"] == "scheduled" && st()["failures"] == 0
        @test K.record_row(kb, id).label == "Written up by a stand-in" && K.record_row(kb, id).source == "zz-fake"
        @test K.document_projects(kb, id) == ["PU"] && isempty(seen[])
        # Run again, an unchanged record is skipped, and the state saved is given back.
        @test waitfor(() -> get(st(), "skipped", 0) == 1)
        @test st()["added"] == 0 && seen[]["runs"] >= 1
        # Scheduled runs that changed nothing leave no job behind; the one that added the record names it.
        ran = filter(j -> j.name == "source zz-fake", K.list_jobs())
        @test all(j -> j.finished === nothing || !isempty(j.ids), ran) && any(j -> j.ids == [id], ran)
        # A failure is tried again later each time, and a success sets it back.
        fail[] = true
        @test waitfor(() -> get(st(), "failures", 0) >= 2)
        @test st()["outcome"] == "failed" && occursin("the service is down", st()["error"])
        @test K.retry_wait(0.3, 1) == 0.3 && K.retry_wait(0.3, 2) == 0.6 && K.retry_wait(3600, 3) == 240 &&
              K.retry_wait(600, 12) == K.SOURCE_RETRY_CAP && K.retry_wait(86400, 30) == 86400
        fail[] = false
        @test waitfor(() -> get(st(), "failures", 1) == 0 && st()["outcome"] == "ok")
        # A run that has written its budget's records stops; the next goes on from there.
        meetings[] = [meeting("m1"); [meeting("m$i") for i in 2:4]]
        @test waitfor(() -> get(st(), "outcome", "") == "spent")
        @test st()["added"] == 2 && occursin("its 2 records", st()["error"])
        @test waitfor(() -> get(st(), "outcome", "") == "ok" && st()["added"] == 1 && st()["skipped"] == 3)
        # Paused, it is not run; run now, it is, paused or not.
        K.pause_source!(kb, "zz-fake")
        @test waitfor(() -> !K.source_running("zz-fake"))
        runs = K.source_state(kb, "zz-fake")["runs"]
        sleep(1)
        @test K.source_state(kb, "zz-fake")["runs"] == runs && st()["paused"]
        job = K.run_source_now!(kb, "zz-fake")
        @test_throws "running already" K.run_source_now!(kb, "zz-fake")
        wait(job)
        @test job.status == :done && job.name == "source zz-fake" && job.result == "0 added, 0 changed, 4 skipped" &&
              K.source_state(kb, "zz-fake")["runs"] == runs + 1 && !K.source_running("zz-fake")
        # A run that fails is a failed job, its error the source's.
        fail[] = true
        job = wait(K.run_source_now!(kb, "zz-fake"))
        @test job.status == :failed && occursin("the service is down", job.error)
        fail[] = false
        K.pause_source!(kb, "zz-fake", false)
        @test !st()["paused"]
        @test_throws "No source zz-gone" K.pause_source!(kb, "zz-gone")
        K.pause_source!(kb, "zz-fake")

        stop[] = true
        wait(loop)

        # A source for the shared service is not started for one person.
        record_source!("zz-shared"; label = "x", modes = (:shared,), every = 60, poll = noop, api = K.PLUGIN_API)
        @test !any(j -> j.name == "source zz-shared", K.due_sources!(kb))
        @test_throws "only in shared mode" K.run_source_now!(kb, "zz-shared")
        K.SHARED_MODE[] = true
        try
            @test only(filter(j -> j.name == "source zz-shared", K.due_sources!(kb))).name == "source zz-shared"
        finally
            K.SHARED_MODE[] = false
        end

        # A one-off command runs no source, however due.
        record_source!("zz-due"; label = "x", every = 1, poll = noop, api = K.PLUGIN_API)
        before = K._KB[]
        K._KB[] = kb
        try
            redirect_stdout(() -> K.cli(["bib"]), devnull)
        finally
            K._KB[] = before
        end
        @test isempty(K.source_status(kb, "zz-due"))

        # Forgetting a source removes its records and its state, and pauses it.
        K.pause_source!(kb, "zz-fake", false)
        @test K.forget_source!(kb, "zz-fake") == 4
        @test isempty(K.query(kb, "SELECT 1 FROM records WHERE source = 'zz-fake'")) && ismissing(K.paper_id(kb, id))
        @test isempty(K.source_state(kb, "zz-fake")) && st()["paused"] && st()["added"] == 0
    finally
        stop[] = true
        K.SOURCES[] = saved
        K.READ_PUT[] = true
        close(kb)
    end
end

@zset "uploading records" begin
    kb = open_kb(temp_config(layers = Layer[]))
    saved = K.SOURCES[]
    K.READ_PUT[] = false
    try
        K.create_project!(kb, "Pumps"; key = "PU", owner = nothing, by = K.person("Ada"))
        # A Markdown file's title is its first heading, its sections the headings below it.
        md = K.markdown_record("""
            # Pump review

            Ada opened.

            ## Results

            It held.

            ### Detail

            Three bar.

            ```
            # not a heading
            ```

            ## Next

            Bea reruns it.
            """)
        @test md.title == "Pump review" && [s.heading for s in md.sections] == ["Pump review", "Results", "Next"]
        @test occursin("### Detail", md.sections[2].text) && occursin("# not a heading", md.sections[2].text)
        @test K.markdown_record("Just text.") == (; title = nothing, sections = [(heading = "Notes", text = "Just text.")])

        # The upload source reads it as one record, dated as given, linked to the page's project.
        dir = mktempdir()
        path = joinpath(dir, "pump review.md")
        write(path, "# Pump review\n\n## Results\n\nIt held.\n")
        @test K.registered_source("upload").label == "Uploaded as a Markdown file"
        run = K.upload_record!(kb, path; date = "2026-10-02", project = "pu", by = "Rowan")
        id = only(run.ids)
        @test run.source.name == "upload" && run.added == 1 && id == K.record_id("upload", "2026-10-02 pump review")
        r = K.record_row(kb, id)
        @test r.label == "Uploaded as a Markdown file" && r.happened == "2026-10-02" && K.paper_row(kb, id).title == "Pump review"
        @test K.document_projects(kb, id) == ["PU"] && only(K.mentions(kb, id)).author == "Rowan"
        @test [s["heading"] for s in K.record_document(kb, id)["sections"]] == ["Results"]
        @test K.source_status(kb, "upload")["trigger"] == "upload" && !haskey(K.source_status(kb, "upload"), "next_at")
        # The same file again is the same record, skipped; without a date, it is the file's.
        @test K.upload_record!(kb, path; date = "2026-10-02").skipped == 1
        @test K.record_row(kb, only(K.upload_record!(kb, path).ids)).happened == string(K.Dates.Date(K.Dates.unix2datetime(mtime(path))))
        @test_throws "No source here reads notes.txt" K.upload_record!(kb, (write(joinpath(dir, "notes.txt"), "x"); joinpath(dir, "notes.txt")))
        @test_throws "has no text" K.upload_record!(kb, (write(joinpath(dir, "empty.md"), "# Title only\n"); joinpath(dir, "empty.md")))
        @test_throws "No project XX" K.upload_record!(kb, path; project = "XX")

        # A plugin's source that accepts the file is asked before Zemi's own.
        read_transcript(run, path) = put!(run, (; key = basename(path), title = "Transcript", date = "2026-10-03",
                                               sections = ["Said" => read(path, String)]))
        task_local_storage(:zemi_plugin, "ZemiFakePlugin") do
            record_source!("zz-transcripts"; label = "Transcribed by a stand-in", accepts = p -> endswith(p, ".md"),
                           read = read_transcript, api = K.PLUGIN_API)
        end
        run = K.upload_record!(kb, path)
        @test run.source.name == "zz-transcripts" && K.record_row(kb, only(run.ids)).label == "Transcribed by a stand-in"
        @test K.upload_record!(kb, path; source = "upload").source.name == "upload"
        record_source!("zz-shared-reader"; label = "x", modes = (:shared,), accepts = p -> true, read = read_transcript, api = K.PLUGIN_API)
        @test_throws "does not read" K.upload_record!(kb, path; source = "zz-shared-reader")

        # Uploaded through the API by whoever runs it.
        call(target, body) = (r = K.handle(kb, K.HTTP.Request("POST", target, ["Content-Type" => "text/markdown"], body));
                              (r.status, K.JSON.parse(String(r.body))))
        s, b = call("/api/records/upload?name=standup.md&date=2026-10-05&project=PU&source=upload", "# Standup\n\nAll well.\n")
        @test s == 200 && b["source"] == "upload" && b["added"] == 1 && K.document_projects(kb, only(b["ids"])) == ["PU"]
        @test call("/api/records/upload?date=2026-10-05", "# Standup\n")[1] == 400
        @test call("/api/records/upload?name=x.md", "")[1] == 400
    finally
        K.SOURCES[] = saved
        K.READ_PUT[] = true
        close(kb)
    end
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
