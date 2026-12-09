# Libraries: PDFs, BibTeX, Zotero, Obsidian vaults, plugins, and each person's library space and folders.
# Each testset is a statement of the file (see runtests.jl).

@zset "plugins" begin
    # A plugins' environment holding the tests' two plugin packages, loaded through `[plugins]`.
    env, notes = mktempdir(), mktempdir()
    fixtures = joinpath(@__DIR__, "plugins")
    zemi = (; uuid = "0e5eba47-1706-456b-9465-8f454330c072", path = pkgdir(K))
    plugins = [(; name = "ZemiTestPlugin", uuid = "94c98385-d235-47cb-9ed8-b7cb2192aef5"),
               (; name = "ZemiOldPlugin", uuid = "859a89f9-2362-47d9-afa1-f8ffc0bd475b")]
    write(joinpath(env, "Project.toml"), "[deps]\n" * join(("$(p.name) = \"$(p.uuid)\"\n" for p in plugins)))
    write(joinpath(env, "Manifest.toml"), "manifest_format = \"2.0\"\n\n" *
          join(("[[deps.$(p.name)]]\ndeps = [\"Zemi\"]\npath = $(repr(joinpath(fixtures, p.name)))\nuuid = \"$(p.uuid)\"\nversion = \"0.1.0\"\n\n"
                for p in plugins)) *
          "[[deps.Zemi]]\npath = $(repr(zemi.path))\nuuid = \"$(zemi.uuid)\"\n")
    write(joinpath(notes, "pumps.md"), "# Pump review\n\nIt held.\n")
    c = temp_config(layers = Layer[], plugins = K.PluginConfig(; env, load = ["ZemiTestPlugin", "ZemiOldPlugin", "ZemiNowhere"]),
                    sources = Dict{String,Any}("zz-folder" => Dict{String,Any}("folder" => notes)))
    kb = open_kb(c)
    saved, path = K.SOURCES[], copy(LOAD_PATH)
    K.READ_PUT[] = false
    try
        # A one-off command loads no plugin.
        before = K._KB[]
        K._KB[] = kb
        try
            redirect_stdout(() -> K.cli(["bib"]), devnull)
        finally
            K._KB[] = before
        end
        @test K.registered_source("zz-folder") === nothing && !(env in LOAD_PATH)

        # One that loads registers its source; one for another interface, or not there, is left out.
        tracked = Module[]
        K.TRACK_PLUGIN[] = m -> push!(tracked, m)
        r = K.load_plugins!(kb.config)
        @test [(p.name, p.loaded) for p in r] == [("ZemiTestPlugin", true), ("ZemiOldPlugin", false), ("ZemiNowhere", false)]
        @test r[1].sources == ["zz-folder"] && occursin("plugin interface 2, and this Zemi's is 1", r[2].error)
        @test occursin("No package ZemiNowhere", r[3].error) && LOAD_PATH[end] == env && LOAD_PATH[1:end-1] == path
        @test nameof.(tracked) == [:ZemiTestPlugin] && K.registered_source("zz-old") === nothing
        s = K.registered_source("zz-folder")
        @test s.plugin == "ZemiTestPlugin" && s.label == "Read from a folder of notes"
        # Its source runs as any does, through its run alone.
        run = K.run_source!(kb, s)
        @test run.added == 1 && K.paper_row(kb, K.record_id("zz-folder", "pumps.md")).title == "Pump review"
        @test K.source_state(kb, "zz-folder") == Dict("read" => 1)
        # The service runs on and shows what became of each.
        resp = K.handle(kb, K.HTTP.Request("GET", "/api/sources"))
        b = K.JSON.parse(String(resp.body))
        @test resp.status == 200 && [p["loaded"] for p in b["plugins"]] == [true, false, false]
        @test only(x for x in b["sources"] if x["name"] == "zz-folder")["plugin"] == "ZemiTestPlugin"
        # Each says how its records arrive, and when the latest changed.
        folder = only(x for x in b["sources"] if x["name"] == "zz-folder")
        @test folder["records"] == 1 && !isempty(folder["latest"])
        @test startswith(only(x for x in K.sources_status(kb) if x["name"] == "obsidian")["arrives"], "As people's libraries are read")
    finally
        K.TRACK_PLUGIN[] = nothing
        K.PLUGINS[] = empty(K.PLUGINS[])
        K.SOURCES[] = saved
        K.READ_PUT[] = true
        empty!(LOAD_PATH); append!(LOAD_PATH, path)
        close(kb)
    end
end

@zset "an Obsidian vault" begin
    # What a note's text and properties are read as.
    @test K.split_frontmatter("---\na: 1\n---\nBody\n") == (yaml = "a: 1", body = "Body\n")
    @test K.split_frontmatter("No properties\n").yaml == "" && K.split_frontmatter("---\nunclosed\n").yaml == ""
    @test K.property_text(K.note_properties("arxiv: 2401.10000"), "arxiv: 2401.10000", "arxiv") == "2401.10000"   # its digits kept
    @test K.wikilink_parts("Estuaries#Mouths|the mouths") == (target = "Estuaries", heading = "Mouths", label = "the mouths")
    v = K.VaultConfig(; space = "people/local", daily_folder = "Daily", daily_format = "YYYY/MM/YYYY-MM-DD")
    @test K.daily_date(v, "Daily/2026/11/2026-11-09.md") == K.Date(2026, 11, 9) && K.daily_date(v, "Notes/2026-11-09.md") === nothing
    @test K.daily_date(K.VaultConfig(; space = "people/local", daily_format = "DD.MM.YYYY dddd"), "09.11.2026 Monday.md") == K.Date(2026, 11, 9)
    # Properties are set line by line, every other byte as it was.
    note = "---\r\ntitle: Tides\r\nauthors:\r\ntags:\r\n  - sea\r\n---\r\nText\r\n"
    @test K.set_properties(note, ["authors" => ["Ada Lovelace", "Bea Hale"], "zemi" => "2401.00001"]) ==
          "---\r\ntitle: Tides\r\nauthors:\r\n  - \"Ada Lovelace\"\r\n  - \"Bea Hale\"\r\ntags:\r\n  - sea\r\nzemi: \"2401.00001\"\r\n---\r\nText\r\n"
    @test K.set_properties("Just text\n", ["zemi" => "x"]) == "---\nzemi: \"x\"\n---\nJust text\n"

    # A person's vault, synced into their library (here as `zemi connect` would put it).
    kb = open_kb(temp_config(layers = Layer[]))
    ada = Int(K.scalar(kb, "INSERT INTO users (email, name, created_at) VALUES ('ada@x.org', 'Ada', ?) RETURNING id", (K.now_iso(),)))
    space = "people/$ada"
    mk(path, text; modified = nothing) = K.put_library_file!(kb, space, "Notes/" * path, text isa String ? Vector{UInt8}(text) : text; modified)
    note(path) = String(K.read_library_file(kb, space, "Notes/" * path))
    gone(path) = K.delete_library_file!(kb, space, "Notes/" * path)
    mk(".obsidian/templates.json", """{"folder": "Templates"}""")
    mk(".obsidian/daily-notes.json", """{"folder": "Daily", "format": "YYYY/MM/YYYY-MM-DD"}""")
    mk(".zemi.toml", "skip = [\"Private\"]\n")
    mk("Templates/Paper.md", "---\narxiv:\nauthors:\n---\n")
    mk("Private/Diary.md", "Not for the knowledge base.\n")
    png = tempname() * ".png"
    K.PNGFiles.save(png, fill(K.RGB{K.N0f8}(0.2, 0.4, 0.6), 20, 30))
    mk("Attachments/plot.png", read(png))
    tidal = "Reading/Tidal mixing.md"
    mk(tidal, """
        ---
        type: "[[Paper]]"
        tags:
          - reading
        arxiv: "2401.00001"
        authors:
        see also:
          - "[[Estuaries]]"
        ---
        # Tidal mixing

        Mixing is strongest at spring tide, as [[Estuaries|estuaries]] show.

        ![[plot.png|A plot]]

        ```dataview
        LIST FROM "Reading"
        ```
        %% a reminder to myself %%
        """; modified = K.DateTime(2020, 1, 1, 12))                         # last changed long ago
    mk("Topics/Estuaries.md", "Where rivers meet the sea: see [[Tidal mixing]] and [[A note not written]].\n")
    daily = "Daily/2026/11/2026-11-09.md"
    mk(daily, "---\ntags: [daily]\n---\nRead about tides [see @arXiv:2401.00001, p. 2; @nobody], not [a link @x](https://example.org).\n")
    K.READ_PUT[] = false
    try
        s = K.registered_source("obsidian")
        @test s.poll === nothing && !s.summarized
        id(path) = K.source_record(kb, "obsidian", "$space/Notes/$path")
        text(i) = join((x["text"] for x in K.record_document(kb, i)["sections"]), "\n")
        notes() = Int(K.scalar(kb, "SELECT count(*) FROM records WHERE source = 'obsidian'"))
        before = note(tidal)
        @test K.vault_roots(K.library_files(kb, space)) == ["Notes"]
        K.read_space!(kb, space)
        # Its notes are records; its templates and the folders it is told to skip are not read.
        @test notes() == 3 && first.(K.vault_files(kb, K.vault_config(kb, space, "Notes")).files) == ["Attachments/plot.png"]
        @test id("Private/Diary.md") === nothing && id("Templates/Paper.md") === nothing
        t, e, d = id(tidal), id("Topics/Estuaries.md"), id(daily)
        @test K.paper_row(kb, t).title == "Tidal mixing" && K.paper_row(kb, e).title == "Estuaries"
        @test K.record_row(kb, d).happened == "2026-11-09"                                    # a daily note's day, from its path
        # Ada's alone: her notes, and the paper her note brings in, which the group does not have.
        @test all(i -> K.document_holders(kb, i) == [ada] && K.scalar(kb, "SELECT access FROM papers WHERE doc_id = ?", (i,)) == "private",
                  [t, e, d, "2401.00001"])
        # Her library's documents are those read from her space; whoever runs a knowledge base for
        # themselves holds those of its own space by their account.
        @test issubset([t, e, d], K.space_documents(kb, space))
        @test K.space_holder(kb, "people/local") == K.owner(kb).id && K.library_space(K.local_caller(kb)) == "people/local"
        # A paper note brings its paper in, and its record refers to it; links are references to the notes' records and papers.
        @test only(K.mentions(kb, "2401.00001")).source == "obsidian"
        @test occursin("as @[estuaries](record:$e) show", text(t)) && occursin("A note on @[Tidal mixing](paper:2401.00001).", text(t))
        @test occursin("- see also: @[Estuaries](record:$e)", text(t)) && occursin("- tags: reading", text(t))
        @test occursin("![A plot](img-1)", text(t)) && length(K.record_document(kb, t)["figures"]) == 1
        @test !occursin("dataview", text(t)) && !occursin("reminder", text(t))
        @test occursin("see @[Tidal mixing](paper:2401.00001) and A note not written.", text(e))
        # A citation names the documents it can, labelled as in prose, keeping its words; a link's text is no citation.
        @test occursin(r"tides \(see @\[[^\]]+\]\(paper:2401\.00001\), p\. 2; @nobody\), not \[a link @x\]\(https://example.org\)", text(d))
        @test K.cited_document(kb, "arXiv:2401.00001") == "2401.00001" && K.cited_document(kb, "nobody") === nothing
        @test K.cited_document(kb, K.cite_key(kb, e)) == e && K.cite_label(kb, e) == "Estuaries" * (isempty(K.key_base(kb, e)[2]) ? "" : ", " * K.key_base(kb, e)[2])
        # What the Obsidian plugin asks of a note, as Ada: its record and how it is cited; and how a document is cited.
        as_ada = K.Caller(ada, "Ada", "ada@x.org", Set(K.PERMISSION_NAMES), :session, nothing)
        ask(target) = (r = K.handle(kb, K.HTTP.Request("GET", target), as_ada); (r.status, r.status == 200 ? K.JSON.parse(String(r.body)) : nothing))
        st, got = ask("/api/library/note?path=Notes/Topics/Estuaries.md")
        @test st == 200 && got["id"] == e && got["cite"]["cite"] == "[@$(K.cite_key(kb, e))]"
        @test ask("/api/library/note?path=Notes/Topics/Nothing.md")[1] == 404
        @test ask("/api/cite/2401.00001")[2]["cite"] == "[@arXiv:2401.00001]"
        # The documents a note's citation keys name, for the plugin to link them; a key naming none, or a document
        # the caller may not see, is nothing.
        st, got = ask("/api/cited?keys=arXiv:2401.00001,$(K.cite_key(kb, e)),nobody")
        @test st == 200 && got["nobody"] === nothing && got["arXiv:2401.00001"]["id"] == "2401.00001"
        @test got[K.cite_key(kb, e)]["kind"] == "record" && got[K.cite_key(kb, e)]["label"] == K.cite_label(kb, e)
        bea = K.Caller(ada + 1, "Bea", "bea@x.org", Set(K.PERMISSION_NAMES), :session, nothing)
        @test K.JSON.parse(String(K.handle(kb, K.HTTP.Request("GET", "/api/cited?keys=$(K.cite_key(kb, e))"), bea).body))[K.cite_key(kb, e)] === nothing
        # A note's page opens it in Obsidian, in the vault named by its folder, or as its settings name it.
        @test K.obsidian_link(kb, e) == "obsidian://open?vault=Notes&file=Topics%2FEstuaries.md" && K.obsidian_link(kb, "2401.00001") == ""
        # Her notes are hers alone: not seen, listed, found or served to anyone else, someone with every permission included.
        for i in (t, e, d)
            @test !K.document_visible(kb, bea, i) && i in K.unfound_documents(kb, bea)
        end
        @test !any(r -> r.source == "obsidian", K.visible_records(kb, bea))
        @test K.record_site_response(kb, bea, "/kb-data/records/$e.json").status == 404
        # Its page opens it in Obsidian for her alone, whoever else she lets see it.
        her = K.Caller(ada, "Ada", "ada@x.org", Set(K.PERMISSION_NAMES), :session, nothing)
        @test K.record_page_json(kb, K.paper_row(kb, e), her)["obsidian"] == K.obsidian_link(kb, e)
        K.set_document_access!(kb, e, "open")
        @test K.document_visible(kb, bea, e) && K.record_page_json(kb, K.paper_row(kb, e), bea)["obsidian"] == ""
        K.set_document_access!(kb, e, "private")
        # A note held for her but left open to whoever manages documents is hers alone again once the knowledge base opens.
        K.execute!(kb, "UPDATE papers SET access = 'projects' WHERE doc_id = ?", (d,))
        @test K.document_visible(kb, bea, d)
        close(K.open_kb(kb.config))
        @test K.scalar(kb, "SELECT access FROM papers WHERE doc_id = ?", (d,)) == "private" && !K.document_visible(kb, bea, d)
        mk(".zemi.toml", "skip = [\"Private\"]\nvault = \"Field notes\"\n")
        @test startswith(K.obsidian_link(kb, e), "obsidian://open?vault=Field%20notes&file=")
        # Read for searching, not summarized.
        layers = [Layer(; name = "text", model = "m", unit = :chunk), Layer(; name = "over", model = "m", unit = :section, source = "writer")]
        @test [l.name for l in K.document_layers(kb, t, layers)] == ["text"]
        # Agents are told it is a person's own note, not a record of the group's work.
        @test occursin("$t is a person's own note, from ", K.record_note(kb, t))
        # Given its reference in the library's copy, and nothing else of it changed; Zemi's own writing is not read as an edit.
        after = note(tidal)
        @test occursin("\nzemi: \"2401.00001\"\n", after) && join(filter(l -> !startswith(l, "zemi"), split(after, '\n')), '\n') == before
        @test occursin("\nzemi-cite: \"[@arXiv:2401.00001]\"\n", after)                 # to copy into another note
        @test K.record_row(kb, t).happened == "2020-01-01"                    # dated as before Zemi wrote into it
        shas() = Dict(r.doc_id => r.content_sha for r in K.query(kb, "SELECT p.doc_id, x.content_sha FROM records x JOIN papers p ON p.id = x.paper_id"))
        was = shas()
        K.read_space!(kb, space)
        @test shas() == was && note(tidal) == after
        # Once the paper's record is known, the properties the note leaves empty are filled; one it does not use is not added.
        K.execute!(kb, "UPDATE papers SET title = 'On tidal mixing', authors = '[\"Ada Lovelace\"]' WHERE doc_id = '2401.00001'")
        K.read_space!(kb, space)
        props = K.note_properties(K.split_frontmatter(note(tidal)).yaml)
        @test props["authors"] == ["Ada Lovelace"] && !haskey(props, "title") && props["zemi"] == "2401.00001"
        @test startswith(K.cite_label(kb, "2401.00001"), "Lovelace")
        # Not over a version changed meanwhile: the person's edit stands, and is read in the next run.
        @test_throws "has changed" K.put_library_file!(kb, space, "Notes/$tidal", Vector{UInt8}("x"); base = "0"^64)
        # A note moved keeps its record; one deleted is removed.
        mk("Places/Estuaries.md", note("Topics/Estuaries.md"))
        gone("Topics/Estuaries.md")
        gone(daily)
        K.read_space!(kb, space)
        @test id("Places/Estuaries.md") == e && id("Topics/Estuaries.md") === nothing
        @test id(daily) === nothing && ismissing(K.paper_id(kb, d))
        # A note naming another paper: the notes linking to it follow.
        mk(tidal, replace(note(tidal), "arxiv: \"2401.00001\"" => "arxiv: \"2401.00002\""))
        K.read_space!(kb, space)
        @test occursin("see @[Tidal mixing](paper:2401.00002)", text(e))
        # A vault gone from the space takes its notes' records with it.
        gone(".obsidian/templates.json"); gone(".obsidian/daily-notes.json")
        K.read_space!(kb, space)
        @test notes() == 0 && isempty(K.load_vault_index(kb, K.VaultConfig(; space, root = "Notes")))
        # The spaces read as the service starts: those with files, and those read before.
        @test space in K.library_spaces(kb)
    finally
        K.READ_PUT[] = true
        close(kb)
    end
end

@zset "PDFs in a library" begin
    dir = mktempdir()
    pdf(name, title) = (write(joinpath(dir, "$name.txt"), "%%MediaBox 0 0 612 792\n%%Font F1 Helvetica\nBT /F1 24 Tf 72 700 Td ($title) Tj ET\n");
                        run(`$MUTOOL create -o $(joinpath(dir, "$name.pdf")) $(joinpath(dir, "$name.txt"))`); read(joinpath(dir, "$name.pdf")))
    kb = open_kb(temp_config(layers = Layer[]))
    user(email) = Int(K.scalar(kb, "INSERT INTO users (email, name, created_at) VALUES (?, '', ?) RETURNING id", (email, K.now_iso())))
    ada, bea = user("ada@x.org"), user("bea@x.org")
    saved = K.UPLOAD_LOOKUP[]
    K.UPLOAD_LOOKUP[] = (p; contact = "") -> nothing
    K.READ_PUT[] = false
    try
        K.put_library_file!(kb, "people/$ada", "Papers/Sediment budgets.pdf", pdf("a", "Sediment budgets of estuaries"))
        K.read_space!(kb, "people/$ada")
        id = K.load_library_state(kb, "people/$ada")["pdfs"]["Papers/Sediment budgets.pdf"]["id"]
        # A document, Ada's alone, read like any other.
        @test K.document_holders(kb, id) == [ada] && K.scalar(kb, "SELECT access FROM papers WHERE doc_id = ?", (id,)) == "private"
        @test only(K.mentions(kb, id)).source == "library"
        # The same file in Bea's library is the same document, held for both; gone from Ada's, it is Bea's alone.
        K.put_library_file!(kb, "people/$bea", "x.pdf", pdf("a", "Sediment budgets of estuaries"))
        K.read_space!(kb, "people/$bea")
        @test K.document_holders(kb, id) == sort([ada, bea])
        K.delete_library_file!(kb, "people/$ada", "Papers/Sediment budgets.pdf")
        K.read_space!(kb, "people/$ada")
        @test K.document_holders(kb, id) == [bea]
        # Gone from everyone's, a private document is removed.
        K.delete_library_file!(kb, "people/$bea", "x.pdf")
        K.read_space!(kb, "people/$bea")
        @test ismissing(K.paper_id(kb, id))
        # Queued, a space is read by a job of its own.
        K.put_library_file!(kb, "people/$ada", "Again.pdf", pdf("b", "Tides and mixing"))
        job = K.queue_library!(kb, ["people/$ada"])
        wait(job.done)
        @test job.status == :done && haskey(K.load_library_state(kb, "people/$ada")["pdfs"], "Again.pdf")
    finally
        K.UPLOAD_LOOKUP[] = saved
        K.READ_PUT[] = true
        close(kb)
    end
end

@zset "BibTeX" begin
    b = K.parse_bibtex("""
        % Encoding: UTF-8
        Text between entries is comment, an @ sign too.
        @String{cd = {Coastal Dynamics}}
        @Article{Hale2024,
          author  = {Hale, Rowan A. and Bea {van der Berg} and {World Health Organization} and Ng, Jr, Bea and others},
          title   = {Tidal {DNA} in {\\"O}resund --- a \\emph{review} of \\'{e}tudes \\& \\ss{} \$\\alpha\$-decay},
          journal = cd # { (Oceans)},
          year    = 2024,
          month   = mar,
          doi     = {https://doi.org/10.1000/XYZ.123},
          file    = {:papers/Hale2024.pdf:PDF;Supplement:papers/hale.zip:ZIP;:C\\:\\\\Users\\\\ada\\\\refs\\\\Hale.pdf:PDF},
        }
        @misc(Ng2023, title = "A {"}quoted{"} preprint", eprint = {2401.00001v2}, archivePrefix = {arXiv}, date = {2023-11-05/2024-01})
        @online{Broken, title = {Open}, url = {https://example.org}
        @Book{Who2020, title = {Guidelines}, year = {2020}, eprinttype = {arxiv}, eprint = {hep-th/9901001}}
        @Comment{jabref-meta: fileDirectory:papers;}
        """)
    @test [e.key for e in b.entries] == ["Hale2024", "Ng2023", "Who2020"] && [e.type for e in b.entries] == ["article", "misc", "book"]
    @test b.entries[1].line == 4 && b.meta["fileDirectory"] == "papers"
    @test only(b.problems) == "Line 14: entry Broken has a field with no name"         # left out, and the next read
    f = b.entries[1].fields
    @test K.bib_plain(f["journal"]) == "Coastal Dynamics (Oceans)"
    @test K.bib_plain(f["title"]) == "Tidal DNA in Öresund — a review of études & ß α-decay"
    @test K.bib_plain(b.entries[2].fields["title"]) == "A \"quoted\" preprint"
    @test K.bib_names(f["author"]) == [(name = "Rowan A. Hale", organization = false), (name = "Bea van der Berg", organization = false),
                                       (name = "World Health Organization", organization = true), (name = "Bea Ng Jr", organization = false),
                                       (name = "others", organization = false)]
    @test K.bib_date(f) == "2024-03" && K.bib_date(b.entries[2].fields) == "2023-11-05" && K.bib_date(b.entries[3].fields) == "2020"
    @test K.bib_date(Dict("year" => "2021", "month" => "October", "day" => "9")) == "2021-10-09" && K.bib_date(Dict{String,String}()) == ""
    @test K.bib_doi(f) == "10.1000/xyz.123" && K.bib_doi(Dict("url" => "https://doi.org/10.1/A")) == "10.1/a"
    @test K.bib_files(f["file"]) == ["papers/Hale2024.pdf", "C:\\Users\\ada\\refs\\Hale.pdf"]
    @test K.bib_files("/home/ada/a.pdf;/home/ada/b.PDF") == ["/home/ada/a.pdf", "/home/ada/b.PDF"]
    @test K.bib_arxiv(b.entries[2].fields) == "2401.00001" && K.bib_arxiv(b.entries[3].fields) == "hep-th/9901001"
    @test K.bib_arxiv(Dict("journal" => "arXiv preprint arXiv:2402.01234")) == "2402.01234" && K.bib_arxiv(f) === nothing
    @test K.bib_arxiv(Dict("eprint" => "123", "archiveprefix" => "HAL")) === nothing
    @test K.bib_plain("\\v{s}\\c{c}\\'\\i\\o{}rsted \\href{https://x.org}{site} a~b \\textit{x}\\unknown y") == "šçíørsted site a b xy"
    # What an entry says of its work, as a resource is made of it.
    w = K.bib_work(K.parse_bibtex("""@InCollection{c, editor = {Ng, Bea}, title = {Floods}, subtitle = {A survey}, booktitle = {Rivers},
                                     institution = {Survey Office}, urldate = {2025-01-02T10:00}, note = {Draft}, abstract = {On floods.}}""").entries[1])
    @test w.title == "Floods: A survey" && w.authors == ["Bea Ng"] && w.container == "Rivers" && w.publisher == "Survey Office"
    @test w.type == "book section" && w.accessed == "2025-01-02" && w.note == "On floods.\n\nDraft"
    # The PDF a `file` field names: from the .bib's folder, from JabRef's file directory, or a path from another machine by how it ends.
    files = [(; path = p) for p in ["Refs/references.bib", "Refs/papers/a.pdf", "Refs/pdfs/b.pdf", "Other/papers/c.pdf", "Refs/x/c.pdf"]]
    @test K.bib_pdf(files, "Refs/references.bib", "papers/a.pdf").path == "Refs/papers/a.pdf"
    @test K.bib_pdf(files, "Refs/references.bib", "b.pdf"; meta = Dict("fileDirectory" => "pdfs")).path == "Refs/pdfs/b.pdf"
    @test K.bib_pdf(files, "Refs/references.bib", "C:\\Users\\ada\\Refs\\papers\\a.pdf").path == "Refs/papers/a.pdf"
    @test K.bib_pdf(files, "Refs/references.bib", "/home/ada/x/c.pdf").path == "Refs/x/c.pdf"        # not Other's, outside the folder
    @test K.bib_pdf(files, "Refs/references.bib", "/home/ada/gone.pdf") === nothing
end

@zset "bibliographies in a library" begin
    dir = mktempdir()
    pdf(name, title) = (write(joinpath(dir, "$name.txt"), "%%MediaBox 0 0 612 792\n%%Font F1 Helvetica\nBT /F1 24 Tf 72 700 Td ($title) Tj ET\n");
                        run(`$MUTOOL create -o $(joinpath(dir, "$name.pdf")) $(joinpath(dir, "$name.txt"))`); read(joinpath(dir, "$name.pdf")))
    kb = open_kb(temp_config(layers = Layer[]))
    user(email) = Int(K.scalar(kb, "INSERT INTO users (email, name, created_at) VALUES (?, '', ?) RETURNING id", (email, K.now_iso())))
    ada, bea = user("ada@x.org"), user("bea@x.org")
    space = "people/$ada"
    saved = (K.UPLOAD_LOOKUP[], K.DOI_COPIES[], K.ARXIV_TITLE_SEARCH[])
    K.UPLOAD_LOOKUP[] = (p; contact = "") -> nothing
    K.DOI_COPIES[] = (doi; contact = "") -> doi == "10.1/onarxiv" ? (; arxiv = "2401.00002", pdfs = String[]) : (; arxiv = nothing, pdfs = String[])
    K.ARXIV_TITLE_SEARCH[] = (t, c) -> K.PaperMeta[]
    K.READ_PUT[] = false
    bib = """
        % Encoding: UTF-8

        @Article{Hale2024,
          author  = {Hale, Rowan and Ng, Bea},
          title   = {Sediment budgets of {E}stuaries},
          journal = {Coastal Dynamics},
          year    = {2024},
          doi     = {10.1/linked},
          file    = {:papers/Hale2024.pdf:PDF},
        }

        @Misc{Ng2023,
          author        = {Ng, Bea},
          title         = {Tidal mixing},
          year          = {2023},
          eprint        = {2401.00001},
          archiveprefix = {arXiv},
        }

        @Article{Lovelace2021,
          author = {Lovelace, Ada},
          title  = {Floods in a small catchment},
          year   = {2021},
          doi    = {10.1/onarxiv},
        }

        @Book{Who2020,
          author    = {{World Health Organization}},
          title     = {Guidelines for {W}ater {Q}uality},
          publisher = {WHO Press},
          date      = {2020-05},
          doi       = {10.1/closed},
        }

        @Online{Portal,
          title   = {Tide gauge portal},
          url     = {https://example.org/tides},
          urldate = {2025-01-02},
          file    = {:/Users/ada/Dropbox/Refs/papers/gone.pdf:PDF},
        }

        @Article{Remote,
          title = {Groundwater recharge},
          file  = {:C\\:\\\\Users\\\\ada\\\\Refs\\\\papers\\\\remote.pdf:PDF},
        }

        @Misc{Broken, title = {x}, = {y}}

        @Comment{jabref-meta: databaseType:biblatex;}
        """
    put(path, bytes) = K.put_library_file!(kb, space, path, bytes isa String ? Vector{UInt8}(bytes) : bytes)
    put("Refs/references.bib", bib)
    put("Refs/papers/Hale2024.pdf", pdf("hale", "Sediment budgets"))
    put("Refs/papers/remote.pdf", pdf("remote", "Groundwater recharge"))
    put("Refs/papers/loose.pdf", pdf("loose", "A loose paper"))
    as_ada = K.Caller(ada, "Ada", "ada@x.org", Set(K.PERMISSION_NAMES), :session, nothing)
    as_bea = K.Caller(bea, "Bea", "bea@x.org", Set(K.PERMISSION_NAMES), :session, nothing)
    ask(target, who = as_ada) = (r = K.handle(kb, K.HTTP.Request("GET", target), who); (r.status, String(r.body)))
    private(id) = K.document_holders(kb, id) == [ada] && K.scalar(kb, "SELECT access FROM papers WHERE doc_id = ?", (id,)) == "private"
    try
        K.read_space!(kb, space)
        state = K.load_library_state(kb, space)
        entries = state["bibs"]["Refs/references.bib"]["entries"]
        id(key) = entries[key]["id"]
        # The PDF an entry links, read under the entry's title, authors, year and DOI.
        hale = id("Hale2024")
        p = K.paper_row(kb, hale)
        @test startswith(hale, "doc-") && p.title == "Sediment budgets of Estuaries" && K.json_list(p.authors) == ["Rowan Hale", "Bea Ng"]
        @test p.published == "2024" && p.doi == "10.1/linked" && only(K.mentions(kb, hale)).source == "bibtex"
        # Its arXiv paper; the arXiv copy of its DOI; and a path from another machine, found by how it ends.
        @test id("Ng2023") == "2401.00001" && id("Lovelace2021") == "2401.00002"
        @test K.paper_row(kb, id("Remote")).title == "Groundwater recharge" && entries["Remote"]["pdf"] == "Refs/papers/remote.pdf"
        # With no copy to read, a resource made of the entry.
        who = id("Who2020")
        r = K.resource_row(kb, who)
        @test K.is_resource(who) && r.source == "bibtex" && r.type == "book" && r.publisher == "WHO Press" && r.published == "2020-05"
        @test K.json_list(r.organizations) == ["World Health Organization"] && r.doi == "10.1/closed"
        @test K.resource_row(kb, id("Portal")).type == "web page" && K.resource_row(kb, id("Portal")).accessed == "2025-01-02"
        # Each is Ada's alone; the PDFs entries link are theirs, and a PDF no entry links is read as one.
        @test all(private, [id(k) for k in keys(entries)])
        @test collect(keys(state["pdfs"])) == ["Refs/papers/loose.pdf"]
        # Her keys cite them, for her: in notes, the Cite panel, the documents a note cites and her bibliography.
        @test K.cited_document(kb, "Ng2023"; space) == "2401.00001" && K.cited_document(kb, "Ng2023") === nothing
        @test K.cite_key(kb, "2401.00001"; space) == "Ng2023" && K.cite_key(kb, "2401.00001") == "arXiv:2401.00001"
        @test occursin("\"Ng2023\":{", replace(ask("/api/cited?keys=Ng2023")[2], " " => "")) && occursin("2401.00001", ask("/api/cited?keys=Ng2023")[2])
        @test occursin("[@Ng2023]", ask("/api/cite/2401.00001")[2])
        @test ask("/api/cited?keys=Ng2023", as_bea)[2] == "{\"Ng2023\":null}"
        text = ask("/api/bib")[2]
        @test occursin("@article{Ng2023,", text) && occursin("@article{arXiv:2401.00001,", text) && occursin("@book{Who2020,", text)
        @test count("@", ask("/api/bib?keys=Ng2023")[2]) == 1 && !occursin("Ng2023", ask("/api/bib", as_bea)[2])
        # What her library shows: the file's entries and documents, the files an entry links that are not here, what could not be read.
        folder = only(K.library_overview(kb, as_ada)["folders"])
        b = only(folder["bibliographies"])
        @test b["path"] == "Refs/references.bib" && b["entries"] == 6 && b["documents"] == 6 && folder["documents"] == 7
        @test b["missing"] == [Dict("key" => "Portal", "files" => ["/Users/ada/Dropbox/Refs/papers/gone.pdf"])]
        @test length(b["problems"]) == 1 && occursin("Broken", only(b["problems"]))
        # Read again unchanged, nothing is brought in again.
        n = K.scalar(kb, "SELECT count(*) FROM mentions")
        K.read_space!(kb, space)
        @test K.scalar(kb, "SELECT count(*) FROM mentions") == n
        # Edited in JabRef: an entry edited is the same document; one given a PDF becomes that paper in its resource's place;
        # one removed lets its document go.
        put("Refs/papers/who.pdf", pdf("who", "Guidelines for water quality"))
        edited = replace(bib, "title         = {Tidal mixing}" => "title         = {Tidal mixing in estuaries}",
                         "  doi       = {10.1/closed},\n" => "  doi       = {10.1/closed},\n  file      = {:papers/who.pdf:PDF},\n",
                         r"@Article\{Lovelace2021,.*?\n\}\n"s => "")
        put("Refs/references.bib", edited)
        K.read_space!(kb, space)
        entries = K.load_library_state(kb, space)["bibs"]["Refs/references.bib"]["entries"]
        @test id("Ng2023") == "2401.00001" && !haskey(entries, "Lovelace2021") && ismissing(K.paper_id(kb, "2401.00002"))
        @test startswith(id("Who2020"), "doc-") && ismissing(K.paper_id(kb, who)) && K.current_document(kb, who) == id("Who2020")
        @test K.cited_document(kb, "Who2020"; space) == id("Who2020") && K.paper_row(kb, id("Who2020")).doi == "10.1/closed"
        # Bea's key of the same name is hers: each cites their own by it.
        K.put_library_file!(kb, "people/$bea", "Bib/mine.bib", Vector{UInt8}("@misc{Ng2023, title = {Another}, eprint = {2401.00005}}"))
        K.read_space!(kb, "people/$bea")
        @test K.cited_document(kb, "Ng2023"; space = "people/$bea") == "2401.00005" && K.cited_document(kb, "Ng2023"; space) == "2401.00001"
        # The file gone: its entries let their documents go, but for a PDF still in the library, read as one.
        K.delete_library_file!(kb, space, "Refs/references.bib")
        K.read_space!(kb, space)
        @test ismissing(K.paper_id(kb, "2401.00001")) && private(hale) && haskey(K.load_library_state(kb, space)["pdfs"], "Refs/papers/Hale2024.pdf")
        @test K.cited_document(kb, "Hale2024"; space) === nothing
    finally
        K.UPLOAD_LOOKUP[], K.DOI_COPIES[], K.ARXIV_TITLE_SEARCH[] = saved
        K.READ_PUT[] = true
        close(kb)
    end
end

@zset "a project's library" begin
    kb = open_kb(temp_config(layers = Layer[]))
    me, bot = K.person("Rowan"), K.agent("Claude for Rowan")
    K.create_project!(kb, "Edge"; key = "ED", by = me)
    add_papers!(kb, ["2609.00001", "2609.00002"])
    # Each item is in the library at once, with why it matters, and who put it in.
    a = K.library_add!(kb, "ED", "@arXiv:2609.00001"; why = "The scan's method.", by = me)
    b = K.library_add!(kb, "ED", "2609.00002"; why = "A rival result.", by = bot)
    @test [(x.target, x.by_agent) for x in K.library(kb, "ED")] == [("2609.00001", false), ("2609.00002", true)]
    @test_throws "No paper" K.library_add!(kb, "ED", "2609.99999"; by = me)
    @test_throws "A library holds" K.library_add!(kb, "ED", "@ED-1"; by = me)
    @test K.library_add!(kb, "ED", "2609.00001"; why = "Its method.", by = me) == a && first(K.library(kb, "ED")).why == "Its method."
    @test K.library_papers(kb, "ED") == Set(["2609.00001", "2609.00002"])
    @test_throws "only what an agent put in" K.library_remove!(kb, "ED", a; by = bot)
    # What cites an item: the project's tasks that link to it, and its findings that rest on it.
    t = K.create_task!(kb, "ED", "Reproduce the scan"; by = me)
    K.link_task!(kb, t, "paper", "2609.00001"; by = me)
    f = K.create_finding!(kb, "ED", "The scan holds"; evidence = [(; kind = "paper", target = "2609.00001")], by = me)
    x = first(K.library(kb, "ED"))
    @test x.tasks == [t] && x.findings == [f]
    # The project's codebase is always in it, first; agents read it all as text.
    code = K.add_codebase!(kb, mktempdir(); name = "edge")
    K.project_codebase!(kb, "ED", code; by = me)
    @test (first(K.library(kb, "ED")).kind, first(K.library(kb, "ED")).id) == ("codebase", 0)
    text = K.format_library(kb, "ED")
    @test occursin("- paper arXiv:2609.00001: Its method. · cited by $t, $f", text) && occursin("- codebase $code", text)
    # The libraries holding a source, for its page, named there as a full reference.
    K.create_project!(kb, "Wall"; key = "WA", by = me)
    K.library_add!(kb, "WA", "@[2609.00002](paper:2609.00002)"; by = bot)
    @test K.library_holding(kb, "paper", "2609.00002") == Dict("ED" => (; id = b, why = "A rival result."),
                                                              "WA" => (; id = b + 1, why = ""))
    @test K.library_holding(kb, "codebase", code)["ED"].id == 0
    # Searching within it.
    @test [h.doc_id for h in K.search(kb, "2609.00002 2609.00001"; only = Set(["2609.00001"]))] == ["2609.00001"]
    K.library_remove!(kb, "ED", b; by = me)
    @test K.library_papers(kb, "ED") == Set(["2609.00001"])
    settle_jobs()                               # the codebase linked is being read
    close(kb)
end

@zset "a project's research" begin
    kb = open_kb(temp_config(layers = Layer[]))
    me, bot = K.person("Bea"), K.agent("Claude for Bea")
    K.create_project!(kb, "Bleaching"; key = "BL", description = "Why corals bleach under heat stress, and which recover.", by = me)
    add_papers!(kb, ["2609.00001", "2609.00002"])
    # A person's focus area is kept; an agent's is proposed, and the agent changes only its own.
    heat = K.set_project_focus_area!(kb, "BL", "Thermal tolerance", "How much heat a coral and its symbionts bear."; by = me)
    gut = K.set_project_focus_area!(kb, "BL", "Symbiont shuffling", "Corals taking up hardier symbionts."; by = bot)
    @test [(a.name, a.status) for a in K.project_focus_areas(kb, "BL")] == [("Thermal tolerance", "kept"), ("Symbiont shuffling", "proposed")]
    @test_throws "only the focus areas an agent proposed" K.set_project_focus_area!(kb, "BL", "Heat", ""; id = heat, by = bot)
    @test_throws "already" K.set_project_focus_area!(kb, "BL", "Thermal tolerance", ""; by = me)
    @test_throws "Only a person" K.keep_project_focus_area!(kb, "BL", gut; by = bot)
    # The brief judges papers against the kept areas only, with the active milestone as the present goal.
    brief = K.project_brief(kb, "BL")
    @test occursin("The project Bleaching (BL).", brief) && occursin("What it is about: Why corals bleach", brief)
    @test occursin("- Thermal tolerance: How much heat", brief) && !occursin("Symbiont", brief)
    basis = K.project_basis(kb, "BL")
    K.keep_project_focus_area!(kb, "BL", gut; by = me)
    m = K.create_milestone!(kb, "BL", "Survey 2027"; description = "Resurvey the bleached transects.")
    K.set_active_milestone!(kb, "BL", m)
    brief = K.project_brief(kb, "BL")
    @test occursin("- Symbiont shuffling", brief) && occursin("Its present goal: Survey 2027: Resurvey", brief)
    @test K.project_basis(kb, "BL") != basis
    @test occursin("## What BL researches\n\n- Thermal tolerance", (K._KB[] = kb; K.project_context("BL")))
    K.remove_project_focus_area!(kb, "BL", gut; by = me)
    @test [a.name for a in K.project_focus_areas(kb, "BL")] == ["Thermal tolerance"]
    # The judge includes a paper outright; one a person takes out is declined, and not included again
    # until a person adds it.
    i = K.include_in_library!(kb, "BL", "2609.00001"; why = "Measures bleaching thresholds.")
    x = only(K.library(kb, "BL"))
    @test (x.added_by, x.by_agent, x.why) == (K.LIBRARY_JUDGE, true, "Measures bleaching thresholds.")
    @test K.include_in_library!(kb, "BL", "2609.00001"; why = "Again.") === nothing
    @test_throws "only what an agent put in" K.library_remove!(kb, "BL", i; by = bot)       # not the judge's
    K.library_remove!(kb, "BL", i; by = me)
    @test isempty(K.library(kb, "BL")) && K.include_in_library!(kb, "BL", "2609.00001"; why = "Again.") === nothing
    declined() = [String(r.target) for r in K.query(kb, "SELECT target FROM library_declined")]
    @test declined() == ["2609.00001"]
    K.library_add!(kb, "BL", "2609.00001"; by = me)
    @test isempty(declined())
    K.library_remove!(kb, "BL", only(K.library(kb, "BL")).id; by = me)
    # What an agent put in and takes back itself is not declined.
    b = K.library_add!(kb, "BL", "2609.00002"; by = bot)
    K.library_remove!(kb, "BL", b; by = bot)
    @test K.include_in_library!(kb, "BL", "2609.00002"; why = "Recovery rates.") !== nothing
    # Added from the site into a project's library, as the person's own.
    post(body) = (r = K.respond_local(kb, K.HTTP.Request("POST", "/api/documents", ["X-Zemi" => "1", "Content-Type" => "application/json"],
                                                         K.JSON.json(body))); (r.status, K.JSON.parse(String(r.body))))
    status, body = post(Dict("arxiv" => "2609.00003", "read" => false, "project" => "BL", "why" => "Recovery after a mass bleaching."))
    @test status == 200 && body["ids"] == ["2609.00003"]
    x = only(x for x in K.library(kb, "BL") if x.target == "2609.00003")
    @test (x.why, x.by_agent) == ("Recovery after a mass bleaching.", false)
    @test post(Dict("arxiv" => "2609.00004", "read" => false, "project" => "NONE"))[1] == 404
    # An agent's proposals are judged for the project too, to help whoever keeps them.
    K.create_project!(kb, "Recovery"; key = "RC", by = me)
    @test !K.library_out_of_date(kb, "RC")
    K.library_add!(kb, "RC", "2609.00001"; by = bot)
    @test K.library_out_of_date(kb, "RC")
    settle_jobs()                               # recording the paper added through the API
    close(kb)
end

@zset "papers rated for the projects as they are classified" begin
    HTTP, JSON = K.HTTP, K.JSON
    prompts = String[]
    port = 18000 + rand(0:999)
    server = HTTP.serve!("127.0.0.1", port) do req
        push!(prompts, JSON.parse(String(req.body))["messages"][2]["content"])
        reply = occursin("Papers to judge for it", last(prompts)) ?
            Dict("papers" => [Dict("id" => "arXiv:2609.00001v2", "relevance" => 2, "note" => "Thresholds that recovery starts from."),
                              Dict("id" => "2609.00002", "relevance" => 3, "note" => "The project's heat-stress experiments."),
                              Dict("id" => "2609.00003", "relevance" => 3, "note" => "Not asked about.")]) :
            Dict("document_type" => "journal article", "relevance" => 1, "relevance_note" => "Reef work, at a remove.",
                     "projects" => [Dict("key" => "BL", "relevance" => 3, "note" => "Sets the bleaching threshold the project tests."),
                                    Dict("key" => "sv", "relevance" => 1, "note" => "Not a survey method."),
                                    Dict("key" => "XX", "relevance" => 3, "note" => "Not asked about.")])
        HTTP.Response(200, JSON.json(Dict("choices" => [Dict("message" => Dict("content" => JSON.json(reply)))],
                                          "usage" => Dict("prompt_tokens" => 10, "completion_tokens" => 5))))
    end
    try
        s = Summarizer(; name = "stand-in", url = "http://127.0.0.1:$port", model = "m")
        kb = open_kb(temp_config(summarizers = [s], summarizer = "stand-in", code_summarizer = "stand-in", judge = "stand-in",
                                 layers = Layer[]))
        me = K.person("Ada")
        K.create_project!(kb, "Bleaching"; key = "BL", description = "Why corals bleach under heat stress.", by = me)
        K.create_project!(kb, "Surveys"; key = "SV", by = me)
        K.set_project_focus_area!(kb, "BL", "Thermal tolerance", "How much heat corals bear."; by = me)
        add_papers!(kb, ["2609.00001", "2609.00002"])
        K.library_add!(kb, "BL", "2609.00002"; why = "Heat-stress experiments.", by = me)
        c = K.classify!(kb, "2609.00001"; summarizer = "stand-in")
        # Each project is judged with its brief and the papers it works from.
        prompt = only(prompts)
        @test occursin("[BL] The project Bleaching (BL).", prompt) && occursin("- Thermal tolerance: How much heat", prompt)
        @test occursin("(why it matters to the project: Heat-stress experiments.)", prompt) && occursin("[SV] The project Surveys (SV).", prompt)
        # The ratings are kept apart from the classification, each with the brief it was judged against;
        # a paper central to a project is in its library at once.
        @test !haskey(c, "projects") && !haskey(K.classification(kb, "2609.00001"), "projects")
        rated = Dict(String(r.key) => (Int(r.relevance), String(r.note), String(r.basis)) for r in
                     K.query(kb, """SELECT p.key, r.relevance, r.note, r.basis FROM project_relevance r JOIN projects p ON p.id = r.project_id
                                    WHERE r.doc_id = '2609.00001'"""))
        @test rated["BL"] == (3, "Sets the bleaching threshold the project tests.", K.project_basis(kb, "BL"))
        @test rated["SV"][1] == 1 && length(rated) == 2
        @test [(x.target, x.added_by) for x in K.library(kb, "BL")] == [("2609.00002", "Ada"), ("2609.00001", K.LIBRARY_JUDGE)]
        @test isempty(K.library(kb, "SV"))
        # The library and the paper's page show the ratings; a changed brief leaves them out of date.
        judged = last(K.library(kb, "BL"))
        @test judged.rating == (; relevance = 3, note = "Sets the bleaching threshold the project tests.", current = true)
        @test first(K.library(kb, "BL")).rating === nothing
        @test occursin("[included by the judge]: Sets the bleaching threshold the project tests. · rated central for the project",
                       K.format_library(kb, "BL"))
        @test K.project_ratings(kb, "2609.00001") == Dict("BL" => judged.rating, "SV" => (; relevance = 1, note = "Not a survey method.", current = true))
        K.set_project_focus_area!(kb, "BL", "Recovery", "How reefs come back after bleaching."; by = me)
        @test !last(K.library(kb, "BL")).rating.current && !K.project_ratings(kb, "2609.00001")["BL"].current
        # Judging the project rates again its library's papers judged against another brief, or not judged.
        @test K.judge_project!(kb, "BL") == (; rated = 2, included = 0)
        prompt = last(prompts)
        @test occursin("- Recovery: How reefs come back", prompt) && occursin("[2609.00002]", prompt) && occursin("[2609.00001]", prompt)
        @test [(x.target, x.rating) for x in K.library(kb, "BL")] ==
              [("2609.00002", (; relevance = 3, note = "The project's heat-stress experiments.", current = true)),
               ("2609.00001", (; relevance = 2, note = "Thresholds that recovery starts from.", current = true))]
        n = length(prompts)
        @test K.judge_project!(kb, "BL") == (; rated = 0, included = 0) && length(prompts) == n     # nothing out of date, nothing asked
        # Past the number judged at once, the projects holding the paper go first.
        K.PROJECTS_JUDGED[] = 1
        try
            @test [x.key for x in K.projects_to_judge(kb, "2609.00002")] == ["BL"]
        finally
            K.PROJECTS_JUDGED[] = 8
        end
        # A document not open to every reader is judged for no project.
        K.execute!(kb, "UPDATE papers SET access = 'projects' WHERE doc_id = '2609.00002'")
        @test isempty(K.projects_to_judge(kb, "2609.00002"))
        close(kb)
    finally
        close(server)
    end
end

@zset "zotero" begin
    # A stand-in for Zotero's API: a group's items, each with the library version it was last changed in.
    item(key, version, type, title; doi = "", url = "", parent = "", note = "", creators = []) =
        Dict("key" => key, "version" => version, "data" => Dict("key" => key, "itemType" => type, "title" => title, "DOI" => doi, "url" => url,
                                                               "parentItem" => parent, "note" => note, "creators" => creators, "date" => "2021-03-01"))
    items = [item("A1", 1, "journalArticle", "Rainfall over Bali"; doi = "10.1/rain", creators = [Dict("creatorType" => "author", "firstName" => "Bea", "lastName" => "Ng")]),
             item("A2", 1, "journalArticle", "Rainfall over Bali"; doi = "10.1/rain"),
             item("D1", 1, "document", "Copernicus DEM GLO-30"; url = "https://example.org/dem"),
             item("N1", 1, "note", ""; parent = "D1", note = "<p>Data set, CC BY 4.0</p>"),
             item("D2", 1, "document", "Copernicus DEM GLO-30"),
             item("C1", 1, "journalArticle", "A closed paper"; doi = "10.1/closed"),
             item("C2", 1, "journalArticle", "A closed paper"; doi = "10.1/CLOSED"),
             item("B1", 1, "journalArticle", "A paper OpenAlex fails on"; doi = "10.1/boom")]
    # What a citation needs: who published the data set, an organization as its author, and when it was accessed.
    merge!(items[3]["data"], Dict("publisher" => "European Space Agency", "extra" => "Published: Copernicus Data Space",
                                  "creators" => [Dict("creatorType" => "author", "name" => "European Space Agency"),
                                                 Dict("creatorType" => "author", "firstName" => "Rowan", "lastName" => "Hale")]))
    items[4]["data"]["note"] = "<p>Data set, CC BY 4.0. Accessed 5 November 2026</p>"
    booms = Ref(0)
    port = 18000 + rand(0:999)
    asked = String[]
    server = K.HTTP.serve!("127.0.0.1", port) do req
        q = K.HTTP.queryparams(K.HTTP.URI(req.target))
        push!(asked, q["since"])
        since = parse(Int, q["since"])
        latest = maximum(x -> x["version"], items)
        K.HTTP.header(req, "If-Modified-Since-Version", "") == string(latest) && return K.HTTP.Response(304, ["Last-Modified-Version" => string(latest)])
        changed = haskey(q, "itemKey") ? [x for x in items if x["key"] in split(q["itemKey"], ',')] : [x for x in items if x["version"] > since]
        K.HTTP.Response(200, ["Last-Modified-Version" => string(maximum(x -> x["version"], items)), "Total-Results" => string(length(changed))],
                        K.JSON.json(changed))
    end
    saved_api, saved_copies = K.ZOTERO_API[], K.DOI_COPIES[]
    K.ZOTERO_API[] = "http://127.0.0.1:$port"
    opened = Ref(false)                              # the closed paper's copy, found later
    K.DOI_COPIES[] = (doi; contact = "") -> doi == "10.1/boom" && (booms[] += 1) == 1 ? error("OpenAlex is busy") :
                                             doi == "10.1/rain" ? (; arxiv = "2401.00002", pdfs = String[]) :
                                             doi == "10.1/closed" && opened[] ? (; arxiv = "2401.00003", pdfs = String[]) : (; arxiv = nothing, pdfs = String[])
    K.READ_PUT[] = false
    kb = open_kb(temp_config(layers = Layer[]))
    try
        # Run only where the config has its section.
        z = K.registered_source("zotero")
        @test z.configured && !K.used_here(kb, z) && !any(x -> x["name"] == "zotero", K.sources_status(kb))
        K.create_project!(kb, "Wetlands"; key = "WE", owner = nothing, by = K.person("Ada"))
        kb.config = K.with_config(kb.config; sources = Dict{String,Any}("zotero" => Dict{String,Any}("groups" => Dict{String,Any}("1" => "WE"))))
        @test K.used_here(kb, z)
        @test K.code_host_repository("https://github.com/Ada/Geomorphometry.jl") && K.code_host_repository("https://gitlab.com/ada/flow.git")
        @test !K.code_host_repository("https://example.org/dem") && !K.code_host_repository("https://github.com/Ada/Geomorphometry.jl/issues/3")

        # The paper with an arXiv copy, once for its two items; the data set a resource with its note, once for its two;
        # the closed paper a resource with its DOI. All kept in the project's library.
        run = K.SourceRun(kb, z)
        K.zotero_poll(run)
        res = [r.doc_id for r in K.query(kb, "SELECT doc_id FROM papers WHERE kind = 'resource' ORDER BY title")]
        @test length(res) == 2 && !ismissing(K.paper_id(kb, "2401.00002"))
        # An item that failed does not stop the run, and is tried again in the next.
        @test K.state(run)["retry"] == Dict("1" => ["B1"])
        dem = only(r for r in res if K.paper_row(kb, r).title == "Copernicus DEM GLO-30")
        @test K.resource_row(kb, dem).note == "Data set, CC BY 4.0. Accessed 5 November 2026" && K.resource_row(kb, dem).type == "document" && K.paper_row(kb, dem).published == "2021-03-01"
        closed = only(r for r in res if r != dem)
        @test K.paper_row(kb, closed).doi == "10.1/closed"
        @test Set(x.target for x in K.library(kb, "WE")) == Set(["2401.00002", dem, closed])
        @test K.state(run)["versions"] == Dict("1" => 1) && [m.source for m in K.mentions(kb, "2401.00002")] == ["zotero"]
        # Nothing changed since: Zotero says so, and only the item that failed is asked for again.
        K.zotero_poll(run)
        @test K.state(run)["versions"] == Dict("1" => 1) && K.state(run)["retry"] == Dict("1" => String[])

        # Where it appeared, who published it, which authors are organizations, and when it was accessed.
        d = K.resource_row(kb, dem)
        @test (d.container, d.publisher, d.accessed) == ("Copernicus Data Space", "European Space Agency", "2026-11-05")
        @test K.json_list(d.organizations) == ["European Space Agency"]
        bib = K.bib_entry(kb, dem)
        @test startswith(bib, "@misc{$(K.cite_key(kb, dem)),") && occursin("author = {{European Space Agency} and Hale, Rowan}", bib)
        @test occursin("howpublished = {Copernicus Data Space}", bib) && !occursin("note = ", bib)
        @test occursin("url = {https://example.org/dem}", bib) && occursin("urldate = {2026-11-05}", bib)
        @test occursin("docpage = {kb/resources/", bib)
        # A run made by an older reading reads the whole library again: its resources gain what is read
        # now, and items that are one work stay one document.
        resources() = K.scalar(kb, "SELECT count(*) FROM papers WHERE kind = 'resource'")
        before = resources()
        K.save_state!(run, merge(K.state(run), Dict("reading" => 1)))
        empty!(asked)
        K.zotero_poll(run)
        @test asked == ["0"] && K.state(run)["reading"] == K.ZOTERO_READING && resources() == before
        # A copy of a closed paper found since: the paper takes its resource's place.
        opened[] = true
        K.save_state!(run, merge(K.state(run), Dict("reading" => 1)))
        K.zotero_poll(run)
        @test resources() == before - 1 && ismissing(K.paper_id(kb, closed)) && K.current_document(kb, closed) == "2401.00003"
        @test "2401.00003" in [x.target for x in K.library(kb, "WE")] && !(closed in [x.target for x in K.library(kb, "WE")])

        # The next run asks only for what changed since; a document dropped here is not brought in again.
        K.drop!(kb, dem; by = "Ada", why = "Not ours")
        items[3]["version"] = 2; items[3]["data"]["title"] = "Copernicus DEM GLO-30 (2021)"
        push!(items, item("R1", 2, "report", "Treatment wetlands"))
        run = K.SourceRun(kb, z)
        K.zotero_poll(run)
        @test "1" in asked && ismissing(K.paper_id(kb, dem)) && run.dropped == 1
        @test K.state(run)["retry"] == Dict("1" => String[]) && any(r -> K.paper_row(kb, r.doc_id).title == "A paper OpenAlex fails on",
                                                                    K.query(kb, "SELECT doc_id FROM papers WHERE kind = 'resource'"))
        wet = only(r.doc_id for r in K.query(kb, "SELECT doc_id FROM papers WHERE kind = 'resource'")
                   if K.paper_row(kb, r.doc_id).title == "Treatment wetlands")
        # A report is a technical report of its institution; without one, a misc.
        @test startswith(K.bib_entry(kb, wet), "@misc{")
        items[end]["version"] = 3; items[end]["data"]["institution"] = "University of Kassel"
        K.zotero_poll(run)
        @test startswith(K.bib_entry(kb, wet), "@techreport{") && occursin("institution = {University of Kassel}", K.bib_entry(kb, wet))
        # Restored, the next run brings it back, though Zotero has no change to it.
        K.restore!(kb, dem; by = "Ada")
        empty!(asked)
        K.zotero_poll(run)
        @test !ismissing(K.paper_id(kb, dem)) && K.paper_row(kb, dem).title == "Copernicus DEM GLO-30 (2021)"
    finally
        K.ZOTERO_API[], K.DOI_COPIES[] = saved_api, saved_copies
        K.READ_PUT[] = true
        close(server)
        close(kb)
    end
end

@zset "the Zotero prescreen" begin
    HTTP, JSON = K.HTTP, K.JSON
    item(key, type, title; doi = "", url = "") =
        Dict("key" => key, "version" => 1, "data" => Dict("key" => key, "itemType" => type, "title" => title, "DOI" => doi, "url" => url,
                                                          "creators" => [], "date" => "2025"))
    items = [item("P1", "journalArticle", "Rain over the hills"; doi = "10.1/rain"),
             item("J1", "journalArticle", "A digital elevation model"; doi = "10.1/dem"),
             item("W1", "document", "Floods in the south"; url = "https://example.org/floods"),
             item("S1", "document", "Untitled stub"),
             item("L1", "document", "Left out by the model")]
    # What the model says of each, by key; one it leaves out, and a key it was not asked about.
    says = Dict("P1" => Dict("as" => "paper", "sure" => true, "why" => "a research article"),
                "J1" => Dict("as" => "resource", "type" => "dataset", "sure" => true, "why" => "a data set filed as an article"),
                "W1" => Dict("as" => "resource", "type" => "news", "sure" => false, "why" => "a news story, perhaps a report"),
                "S1" => Dict("as" => "skip", "sure" => true, "why" => "a placeholder"),
                "X9" => Dict("as" => "paper", "sure" => true, "why" => "not asked"))
    asked = Ref(0)
    port = 18000 + rand(0:999)
    server = HTTP.serve!("127.0.0.1", port) do req
        path = HTTP.URI(req.target).path
        if endswith(path, "/chat/completions")
            asked[] += 1
            content = JSON.parse(String(req.body))["messages"][2]["content"]
            prompt = content isa String ? content : join((p["text"] for p in content if p["type"] == "text"), "\n")
            keys = [m[1] for m in eachmatch(r"- key: (\w+);", prompt)]
            reply = Dict("items" => [merge(Dict("key" => k), says[k]) for k in [keys; "X9"] if haskey(says, k)])
            HTTP.Response(200, JSON.json(Dict("choices" => [Dict("message" => Dict("content" => "Sorted: " * JSON.json(reply)))],
                                              "usage" => Dict("prompt_tokens" => 10, "completion_tokens" => 5))))
        else
            HTTP.Response(200, ["Last-Modified-Version" => "1", "Total-Results" => string(length(items))], JSON.json(items))
        end
    end
    saved = (K.ZOTERO_API[], K.DOI_COPIES[], K.ZOTERO_PRESCREEN[])
    K.ZOTERO_API[] = "http://127.0.0.1:$port"
    tried = String[]
    K.DOI_COPIES[] = (doi; contact = "") -> (push!(tried, doi); doi == "10.1/rain" ? (; arxiv = "2401.00003", pdfs = String[]) : (; arxiv = nothing, pdfs = String[]))
    K.ZOTERO_PRESCREEN[] = K.zotero_prescreen
    K.READ_PUT[] = false
    s = Summarizer(; name = "fake", url = "http://127.0.0.1:$port", model = "fake-model")
    kb = open_kb(temp_config(summarizers = [s], summarizer = "fake", code_summarizer = "fake", judge = "fake", layers = Layer[],
                             sources = Dict{String,Any}("zotero" => Dict{String,Any}("groups" => Dict{String,Any}("1" => "WE")))))
    try
        K.create_project!(kb, "Wetlands"; key = "WE", owner = nothing, by = K.person("Ada"))
        run = K.SourceRun(kb, K.registered_source("zotero"))
        K.zotero_poll(run)
        # The paper is looked for by its DOI; the data set filed as an article is not, and is a data set.
        @test tried == ["10.1/rain"] && !ismissing(K.paper_id(kb, "2401.00003"))
        resource(title) = only(r.doc_id for r in K.query(kb, "SELECT doc_id, title FROM papers WHERE kind = 'resource'") if r.title == title)
        @test K.resource_row(kb, resource("A digital elevation model")).type == "dataset"
        # One it is unsure of comes in as the prescreen's, with its reason; a placeholder is not brought in.
        lib = Dict(x.target => x for x in K.library(kb, "WE"))
        news = resource("Floods in the south")
        @test K.resource_row(kb, news).type == "news" && lib[news].by_agent && occursin("perhaps a report", lib[news].why)
        @test !lib["2401.00003"].by_agent && !lib[resource("A digital elevation model")].by_agent
        @test K.scalar(kb, "SELECT count(*) FROM papers WHERE title = 'Untitled stub'") == 0
        # One the model left out is tried again in the next run, and only it is asked about.
        @test K.state(run)["retry"] == Dict("1" => ["L1"])
        says["L1"] = Dict("as" => "resource", "type" => "web page", "sure" => true, "why" => "a portal")
        before = asked[]
        K.zotero_poll(run)
        @test asked[] == before + 1 && K.resource_row(kb, resource("Left out by the model")).type == "web page"
        @test K.state(run)["retry"] == Dict("1" => String[])
        # The model is told each item's fields, and the group.
        @test K.prescreen_prompt(items[1:1], Dict{String,Vector{String}}(), "Wetland hydrology") |> p ->
              occursin("- key: P1; zotero type: journalArticle; title: Rain over the hills", p) && occursin("Wetland hydrology", p)
    finally
        K.ZOTERO_API[], K.DOI_COPIES[], K.ZOTERO_PRESCREEN[] = saved
        K.READ_PUT[] = true
        close(server)
        close(kb)
    end
end

@zset "zemi obsidian installs the plugin in a vault" begin
    dir = mktempdir()
    withenv("XDG_CACHE_HOME" => joinpath(dir, "cache")) do
        # Built from a copy of the package's source, never in the package's folder.
        seen = Ref("")
        built = K.built_plugin(temp_config(); build = d -> (seen[] = d; write(joinpath(d, "main.js"), "plugin")))
        @test seen[] == built == K.plugin_build_dir() && startswith(built, dir)
        @test isfile(joinpath(built, "package.json")) && isdir(joinpath(built, "src"))
        @test_throws "no main.js" K.built_plugin(temp_config(); build = d -> nothing)
        K.built_plugin(temp_config(); build = d -> write(joinpath(d, "main.js"), "plugin"))

        vault = mkpath(joinpath(dir, "Notes", ".obsidian")) |> dirname
        other = mkpath(joinpath(dir, "Work", ".obsidian")) |> dirname
        settings = mkpath(joinpath(dir, "obsidian"))
        write(joinpath(settings, "obsidian.json"), K.JSON.json(Dict("vaults" => Dict(
            "a" => Dict("path" => vault), "b" => Dict("path" => other), "c" => Dict("path" => joinpath(dir, "gone"))))))
        known = K.obsidian_vaults(settings)
        @test known == sort([vault, other])
        @test K.find_vault("Notes", known) == vault && K.find_vault(other, known) == other
        @test K.find_vault("", [vault]) == vault
        @test_throws "Name the vault" K.find_vault("", known)
        @test_throws "No vault Elsewhere" K.find_vault("Elsewhere", known)

        # Installed and turned on, beside the plugins already on.
        write(joinpath(vault, ".obsidian", "community-plugins.json"), "[\"other\"]")
        to = K.install_plugin!(vault, built)
        @test to == joinpath(vault, ".obsidian", "plugins", "zemi")
        @test sort(readdir(to)) == sort(collect(K.PLUGIN_FILES)) && read(joinpath(to, "main.js"), String) == "plugin"
        @test K.JSON.parsefile(joinpath(vault, ".obsidian", "community-plugins.json")) == ["other", "zemi"]
        K.install_plugin!(vault, built)
        @test K.JSON.parsefile(joinpath(vault, ".obsidian", "community-plugins.json")) == ["other", "zemi"]
        K.install_plugin!(other, built)
        @test K.JSON.parsefile(joinpath(other, ".obsidian", "community-plugins.json")) == ["zemi"]

        # The vault connected as zemi connect does, and the plugin pointed at the site and its folder.
        free = let s = K.Sockets.listen(K.Sockets.localhost, 0); p = Int(K.Sockets.getsockname(s)[2]); close(s); p end
        withenv("ZEMI_CONFIG" => joinpath(dir, "config.toml"), "XDG_DATA_HOME" => joinpath(dir, "data"), "ZEMI_PORT" => string(free)) do
            stub = d -> write(joinpath(d, "main.js"), "plugin")
            data(v) = K.JSON.parsefile(joinpath(v, ".obsidian", "plugins", "zemi", "data.json"))
            K.add_folder!("https://kb.example.org", vault; name = "Notes")
            write(joinpath(vault, ".obsidian", "plugins", "zemi", "data.json"), K.JSON.json(Dict("site" => "x", "papersFolder" => "Refs")))
            said = redirect_stdout(devnull) do
                K.obsidian_cli(["Notes"]; build = stub, known)
            end
            @test data(vault) == Dict("site" => "https://kb.example.org", "folder" => "Notes", "papersFolder" => "Refs",
                                      "syncNow" => K.connect_request_path())         # touched on a save, for a pass now
            @test occursin("https://kb.example.org", last(said)) && !occursin("zemi open", last(said))
            @test length(K.load_connect_config()["folders"]) == 1                     # connected already: kept

            # The knowledge base run here: the vault connected, and synced by it while it runs.
            K.save_connect_config!(Dict("site" => "local"))
            said = redirect_stdout(devnull) do
                K.obsidian_cli([other, "--name", "Work notes"]; build = stub, known)
            end
            cc = K.load_connect_config()
            @test [f["name"] for f in cc["folders"]] == ["Work notes"] && K.synced_by_local(cc)
            @test data(other) == Dict("site" => "http://localhost:$free", "folder" => "Work notes", "syncNow" => K.connect_request_path())
            @test occursin("zemi open", last(said))
        end
    end
    rm(dir; recursive = true, force = true)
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

@zset "personal RSS and Atom feeds" begin
    sh = shared_config(sign_up = :open, default_role = "Learner")
    kb = open_kb(temp_config(shared = sh, layers = Layer[]))
    K.ensure_roles!(kb)
    user(email) = K.sign_in!(kb, sh, "Campus", email; email, verified = true)
    ada, bea = user("ada@example.org"), user("bea@example.org")
    caller(u) = K.session_caller(kb, K.start_session!(kb, u, sh))
    a, b = caller(ada), caller(bea)
    url = "https://journal.example.org/feed"
    rss = """<rss xmlns:dc="urn:dc"><channel><item><title>Field notes</title><guid>article-1</guid>
        <link>https://journal.example.org/field-notes</link><dc:creator>A. Example</dc:creator>
        <description>From the field.</description></item></channel></rss>"""
    atom = """<feed xmlns="http://www.w3.org/2005/Atom"><entry><id>tag:example.org,2026:7</id>
        <title>New work</title><link href="/works/7"/><published>2026-11-27T12:00:00Z</published></entry></feed>"""
    request(c, path, body) = K.handle(kb, K.HTTP.Request("POST", path, ["Content-Type" => "application/json"], K.JSON.json(body)), c)
    poll(fetch) = (r = K.SourceRun(kb, K.registered_source("feeds")); K.poll_personal_feeds(r; fetch); r)
    due() = K.execute!(kb, "UPDATE personal_feeds SET checked = NULL")
    saved = K.READ_PUT[]
    K.READ_PUT[] = false
    try
        @test request(a, "/api/library/feeds", (; url)).status == 200
        K.follow_feed!(kb, ada, url)
        id = only(K.personal_feeds(kb, ada))["id"]
        @test isempty(K.library_overview(kb, b)["feeds"])
        @test request(b, "/api/library/feeds/$id/remove", (;)).status == 200
        @test only(K.personal_feeds(kb, ada))["id"] == id
        K.follow_feed!(kb, bea, url)
        first_run = poll(u -> (; xml = rss, url = u))
        @test first_run.added == 2 && isempty(first_run.touched)
        mine, theirs = only(K.held_documents(kb, ada)), only(K.held_documents(kb, bea))
        @test mine != theirs && K.document_visible(kb, a, mine) && !K.document_visible(kb, b, mine)
        @test mine in K.closed_documents(kb) && theirs in K.closed_documents(kb)
        @test poll(u -> error("already checked")).added == 0
        due()
        @test poll(u -> (; xml = rss, url = u)).skipped == 2
        due()
        revised = replace(rss, "</item>" => "<dc:identifier>doi:10.1234/field</dc:identifier></item>",
                          "/field-notes" => "/updated-location")
        @test poll(u -> (; xml = revised, url = u)).changed == 2
        @test only(K.held_documents(kb, ada)) == mine && occursin("10.1234/field", K.JSON.json(K.record_document(kb, mine)))
        @test_throws "No document" K.contribute_document!(kb, b, mine)
        copyid = K.contribute_document!(kb, a, mine)
        reading = K.READING.job[]
        reading === nothing || wait(reading)
        @test copyid != mine && K.document_visible(kb, b, copyid) && !K.document_visible(kb, b, mine)
        K.unfollow_feed!(kb, ada, id)
        @test isempty(K.personal_feeds(kb, ada)) && mine in K.held_documents(kb, ada)
        due()
        @test poll(u -> (; xml = atom, url = u)).added == 1
        entry = only(K.feed_records(atom, url))
        @test entry.url == "https://journal.example.org/works/7" && entry.date == K.Date(2026, 11, 27)
        due()
        poll(u -> error("unavailable"))
        @test only(K.personal_feeds(kb, bea))["failed"]
        # Unfollowing while an HTTP request is in flight discards its response.
        due()
        raced = poll() do u
            K.unfollow_feed!(kb, bea, only(K.personal_feeds(kb, bea))["id"])
            (; xml = replace(atom, "2026:7" => "2026:8"), url = u)
        end
        @test raced.added == 0
        @test length(K.held_documents(kb, bea)) == 2
        K.follow_feed!(kb, bea, url)
        K.remove_library!(kb, bea)
        @test isempty(K.personal_feeds(kb, bea)) && !ismissing(K.paper_id(kb, copyid))
        @test K.scalar(kb, "SELECT count(*) FROM watch") == 0
        @test_throws ErrorException K.feed_records("<!DOCTYPE rss><rss/>", url)
        @test_throws ErrorException K.feed_url("file:///example")
        @test_throws ErrorException K.feed_url("https://x@example.org/rss")
        for ip in ("127.0.0.1", "10.0.0.1", "169.254.1.1", "::1", "fd00::1", "::ffff:127.0.0.1")
            @test !K.feed_public(parse(K.Sockets.IPAddr, ip))
        end
    finally
        K.READ_PUT[] = saved
        close(kb)
    end
end
