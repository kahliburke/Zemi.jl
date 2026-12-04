# The suite's testsets, each a statement of the file (see runtests.jl).

@zset "arXiv ids" begin
    @test parse_arxiv_id("https://arxiv.org/abs/2602.25777") == (id = "2602.25777", version = "")
    @test parse_arxiv_id("https://arxiv.org/pdf/2401.01234v3") == (id = "2401.01234", version = "v3")
    @test parse_arxiv_id("https://arxiv.org/html/2401.01234v2#S3") == (id = "2401.01234", version = "v2")
    @test parse_arxiv_id("arXiv:2401.01234") == (id = "2401.01234", version = "")
    @test parse_arxiv_id("cond-mat/9703229") == (id = "cond-mat/9703229", version = "")
    @test parse_arxiv_id("https://arxiv.org/abs/math.DG/0501001v1") == (id = "math.DG/0501001", version = "v1")
    @test parse_arxiv_id("https://example.com/paper") === nothing
    @test parse_arxiv_id("not an id") === nothing
    @test parse_arxiv_id("https://doi.org/10.48550/arXiv.2401.01234") == (id = "2401.01234", version = "")
    # The patterns finding one in text are built from the one id pattern.
    @test match(K.ARXIV_IN_QUERY, "see hep-th/9901001v2 too")[1] == "hep-th/9901001"
    @test match(K.ARXIV_IN_REF, "Ada L. 2024, arXiv:2401.01234v1")[1] == "2401.01234"
end

@zset "identifiers" begin
    @test K.normalize_doi("https://doi.org/10.1016/J.Ecolmodel.2012.01.001.") == "10.1016/j.ecolmodel.2012.01.001"
    @test K.normalize_doi("doi: 10.1/ABC)") == "10.1/abc" && K.normalize_doi("10.1/x") == "10.1/x"
    @test K.normalize_title("Larval  Dispersal: on Récifs") == "larval dispersal on recifs"
    @test K.same_title("Énergie des récifs", "ENERGIE DES RECIFS")
    @test K.task_parts(" kb-12 ") == ("KB", 12) && K.task_parts("KB-F3") === nothing && K.task_parts("KB12") === nothing
    @test K.finding_parts("kb-f3") == ("KB", 3) && K.finding_parts("KB-3") === nothing
    @test K.is_task_ref("ED-1") && !K.is_task_ref("x86 64") && K.is_finding_ref("ED-F1") && !K.is_finding_ref("ED-1")
    @test K.ref_project("kb-12") == "KB" && K.ref_project("Kb-F3") == "KB" && K.ref_project("utf8") === nothing
    @test K.slugify("Campus Login!") == "campus-login" && K.slugify("Ada Lovelace.v2"; keep = "._-") == "ada-lovelace.v2"
    @test K.slugify("--Restoration & AI--") == "restoration-ai" && K.slugify("Ada") isa String
end

@zset "kinds of documents" begin
    for (id, kind) in (("2401.00001", K.PAPER), ("hep-th/9901001", K.PAPER), ("doc-0123456789", K.PAPER), ("code-reef", K.CODEBASE),
                       ("rec-notes-survey", K.RECORD))
        @test K.document_kind(id) === kind
    end
    @test K.is_arxiv_id("2401.00001") && !K.is_arxiv_id("doc-0123456789") && !K.is_arxiv_id("code-reef")
    @test K.is_upload("doc-0123456789") && !K.is_upload("2401.00001") && !K.is_upload("code-reef")
    @test K.is_literature("doc-0123456789") && !K.is_literature("code-reef") && !K.is_literature("rec-notes-survey")
    # A record is the group's own: seen by its projects' members, served live, never published or classified.
    @test K.RECORD.access && !K.RECORD.site && !K.RECORD.published && !K.RECORD.classified && !K.RECORD.landscape &&
          !K.RECORD.arxiv && !K.RECORD.pdf && !K.RECORD.tree && K.RECORD.unassigned == "paper.manage"
    @test K.document_page("rec-notes-survey") == "records/rec-notes-survey"
    # With no record summarizer set, records are the paper summarizer's.
    @test K.kind_summarizer(Config(), K.RECORD) == Config().summarizer
    @test K.kind_summarizer(Config(; record_summarizer = "opus-agent-pdf"), "rec-notes-survey") == "opus-agent-pdf"
    # An id of no kind is neither a paper nor on arXiv.
    @test K.document_kind("zzz-reef-survey") === nothing && !K.is_arxiv_id("zzz-reef-survey") && !K.is_literature("zzz-reef-survey")
    @test_throws ErrorException K.normalize_id("zzz-reef-survey")
    @test K.cited_as("2401.00001") == "arXiv:2401.00001" && K.cited_as("doc-0123456789") == "doc-0123456789"
    @test K.document_page("2401.00001") == "papers/2401-00001" && K.document_page("code-reef") == "code/code-reef/"
    @test K.kind_in(k -> k.literature) == "kind IN ('paper')" && K.kind_in(K.CODEBASE; on = "p") == "p.kind IN ('code')"
    @test K.kind_in(k -> k.access) == "kind IN ('code', 'record')"
    @test K.kind_in(k -> false) == "0"
    kb = open_kb(temp_config())
    @test_throws ErrorException add_papers!(kb, ["zzz-reef-survey"])
    # A record stays out of what lists the group's reading, and is not published.
    at = K.now_iso()
    K.execute!(kb, """INSERT INTO papers (doc_id, title, authors, published, metadata_at, added_at, kind, shared)
                      VALUES ('2609.00001', 'Reef patches', '["Ada Lovelace"]', '2026-09-01', ?, ?, 'paper', 0),
                             ('rec-reef-survey', 'Reef survey meeting', '["Ada Lovelace", "Rowan Hale"]', '2026-09-02', ?, ?, 'record', 1)""",
               (at, at, at, at))
    @test only(authors(kb)).papers == ["2609.00001"]
    @test [sp.doc_id for sp in K.site_papers(kb; related = false)] == ["2609.00001"]
    bib = bibliography(kb)                                                    # a record is cited, though not literature
    @test startswith(bib, "% The documents of the knowledge base: 2 entries.") && occursin("@misc{reef-survey-meeting,", bib)
    @test [m.target for m in K.at_reference_matches(kb, "reef") if m.kind == "paper"] == ["2609.00001"]
    @test all(c -> c.id != "rec-reef-survey", K.daily_candidates(kb))
    @test [t.action for t in K.sync_plan(kb; unread = true) if t.id == "rec-reef-survey"] == [:ingest]   # read, not looked up
    @test K.publishable(kb, "2609.00001") && !K.publishable(kb, "rec-reef-survey")
    @test K.refresh_metadata!(kb, ["rec-reef-survey"]) == 0                       # not looked up on arXiv
    close(kb)
end

@zset "arXiv feed" begin
    xml = """<?xml version="1.0" encoding="UTF-8"?>
    <feed xmlns="http://www.w3.org/2005/Atom" xmlns:arxiv="http://arxiv.org/schemas/atom">
      <entry>
        <id>http://arxiv.org/abs/2609.00001v2</id>
        <updated>2026-09-10T00:00:00Z</updated>
        <published>2026-09-01T00:00:00Z</published>
        <title>A Paper
          About Reefs</title>
        <summary>  We study
          things. </summary>
        <author><name>Ada Lovelace</name></author>
        <author><name>Alan Turing</name></author>
        <arxiv:doi>10.1000/xyz</arxiv:doi>
        <arxiv:primary_category term="physics.ao-ph"/>
        <category term="physics.ao-ph"/>
        <category term="math.DS"/>
      </entry>
    </feed>"""
    m = only(parse_arxiv_feed(xml))
    @test m.doc_id == "2609.00001" && m.version == "v2"
    @test m.title == "A Paper About Reefs"
    @test m.abstract == "We study things."
    @test m.authors == ["Ada Lovelace", "Alan Turing"]
    @test m.published == "2026-09-01" && m.updated == "2026-09-10"
    @test m.primary_category == "physics.ao-ph" && m.categories == ["physics.ao-ph", "math.DS"]
    @test m.doi == "10.1000/xyz" && m.journal_ref === nothing

    # When OAI-PMH does not answer, the records come from the search API, asked for by id.
    port = 19000 + rand(0:999)
    asked = String[]
    server = K.HTTP.serve!("127.0.0.1", port) do req
        push!(asked, req.target)
        startswith(req.target, "/oai") ? K.HTTP.Response(503, "busy") : K.HTTP.Response(200, xml)
    end
    saved = (K.OAI_URL[], K.ARXIV_API[])
    K.OAI_URL[], K.ARXIV_API[] = "http://127.0.0.1:$port/oai", "http://127.0.0.1:$port/api/query"
    try
        got = K.fetch_metadata(["2609.00001"], temp_config())
        @test got["2609.00001"].title == "A Paper About Reefs" && got["2609.00001"].version == "v2"
        @test startswith(first(asked), "/oai?") && occursin("id_list=2609.00001", last(asked))
        # A category's new papers too, page by page until one reaches back past the day asked from.
        empty!(asked)
        new = K.list_new_papers("physics.ao-ph", K.Date("2026-08-25"), temp_config())
        @test [m.doc_id for m in new] == ["2609.00001"] && occursin("search_query=cat%3Aphysics.ao-ph", last(asked))
        old = replace(xml, "2026-09-01T" => "2026-08-01T")
        pages = [replace(xml, "</entry>" => "</entry>" * replace(xml[findfirst("<entry>", xml)[1]:findlast("</entry>", xml)[end]], "00001" => "00002")), old]
        server2 = K.HTTP.serve!("127.0.0.1", port + 1) do req
            K.HTTP.Response(200, pages[occursin("start=0", req.target) ? 1 : 2])
        end
        K.ARXIV_API[] = "http://127.0.0.1:$(port + 1)/api/query"
        try
            @test [m.doc_id for m in K.list_new_papers_api("physics.ao-ph", K.Date("2026-08-25"), temp_config(); page_size = 2)] ==
                  ["2609.00001", "2609.00002"]
        finally
            close(server2)
        end
    finally
        K.OAI_URL[], K.ARXIV_API[] = saved
        close(server)
    end
end

@zset "arXiv over OAI-PMH" begin
    # A page of a listing: each paper's fields, names with their letters, and the token for the next page.
    page = """<?xml version="1.0" encoding="UTF-8"?>
    <OAI-PMH xmlns="http://www.openarchives.org/OAI/2.0/"><ListRecords><record><metadata>
      <arXiv xmlns="http://arxiv.org/OAI/arXiv/"><id>2305.17583</id><created>2023-05-27</created><updated>2023-06-28</updated>
        <authors><author><keyname>Corvo</keyname><forenames>Tainá L.</forenames></author><author><keyname>H1 Collaboration</keyname></author>
                 <author><keyname>Smith</keyname><forenames>John</forenames><suffix>Jr</suffix></author></authors>
        <title>Reef crest
          erosion</title><categories>q-bio.PE physics.ao-ph</categories><doi>10.1016/x</doi><journal-ref>Coral Reefs 1 (2023)</journal-ref>
        <abstract>  Tidal flows
          wear it. </abstract></arXiv></metadata></record>
      <resumptionToken cursor="0" completeListSize="2">token|1001</resumptionToken></ListRecords></OAI-PMH>"""
    got = K.parse_oai_records(page)
    m = only(got.papers)
    @test got.token == "token|1001" && m.doc_id == "2305.17583" && m.title == "Reef crest erosion" && m.abstract == "Tidal flows wear it."
    @test m.authors == ["Tainá L. Corvo", "H1 Collaboration", "John Smith Jr"]
    @test (m.published, m.primary_category, m.categories, m.doi, m.journal_ref) ==
          ("2023-05-27", "q-bio.PE", ["q-bio.PE", "physics.ao-ph"], "10.1016/x", "Coral Reefs 1 (2023)")
    unknown = """<OAI-PMH xmlns="http://www.openarchives.org/OAI/2.0/"><error code="idDoesNotExist">Nothing found</error></OAI-PMH>"""
    @test isempty(K.parse_oai_records(unknown).papers) && isempty(K.parse_oai_records(unknown).token)
    # Its versions, from the arXivRaw format.
    raw = """<OAI-PMH xmlns="http://www.openarchives.org/OAI/2.0/"><GetRecord><record><metadata><arXivRaw xmlns="http://arxiv.org/OAI/arXivRaw/">
      <id>2305.17583</id><version version="v1"><date>Sat, 27 May 2023 17:49:18 GMT</date></version>
      <version version="v2"><date>Wed, 28 Jun 2023 09:01:02 GMT</date></version></arXivRaw></metadata></record></GetRecord></OAI-PMH>"""
    @test K.parse_oai_versions(raw) == [(; version = "v1", date = "2023-05-27"), (; version = "v2", date = "2023-06-28")]
    # A category's set, from arXiv's list of them.
    c = temp_config()
    empty!(K.OAI_SETS)
    append!(K.OAI_SETS, ["physics", "physics:nlin", "physics:nlin:CD", "physics:physics:ao-ph", "math:math:DS", "physics:hep-th"])
    @test [K.oai_set(x, c) for x in ("nlin.CD", "physics.ao-ph", "math.DS", "hep-th")] ==
          ["physics:nlin:CD", "physics:physics:ao-ph", "math:math:DS", "physics:hep-th"]
    @test_throws "no OAI-PMH set" K.oai_set("q-bio.XX", c)
    empty!(K.OAI_SETS)
    # A busy answer is waited out with patience, as its Retry-After says, and fails at once without.
    port = 18000 + rand(0:999)
    asked = Ref(0)
    server = K.HTTP.serve!("127.0.0.1", port) do req
        asked[] += 1
        isodd(asked[]) ? K.HTTP.Response(429, ["Retry-After" => "1"], "busy") : K.HTTP.Response(200, "ok")
    end
    try
        @test String(K.arxiv_get("http://127.0.0.1:$port/x", c; patience = 30).body) == "ok" && asked[] == 2
        @test_throws "HTTP 429" K.arxiv_get("http://127.0.0.1:$port/x", c)
    finally
        close(server)
    end
    # The models' and stores' requests: a rate limit waited out, another refusal not tried again.
    tries = Ref(0)
    refused(status) = throw(K.HTTP.StatusError(K.HTTP.Response(status, ["Retry-After" => "0.1"], "no")))
    @test K.with_retry(() -> (tries[] += 1; tries[] == 1 ? refused(429) : :ok), "x") == :ok && tries[] == 2
    tries[] = 0
    @test_throws "x answered HTTP 401" K.with_retry(() -> (tries[] += 1; refused(401)), "x")
    @test tries[] == 1
    # A service that wants its requests spaced is waited for ahead of each try.
    spaced = Ref(0)
    tries[] = 0
    @test K.with_retry(() -> (tries[] += 1; tries[] == 1 ? refused(503) : :ok), "x"; before = () -> spaced[] += 1) == :ok
    @test spaced[] == 2
    @test_throws "x is limiting requests" K.with_retry(() -> refused(429), "x"; patience = 0)
end

@zset "layout" begin
    sizes = [(500.0, 700.0) for _ in 1:3]
    header(p) = block(p, line(span(60, 20, "Running head of the paper $p"; size = 8)))
    blocks = [
        block(1, line(span(20, 300, "arXiv:2609.00001v1 [physics.ao-ph] 1 Sep 2026"; size = 20))),
        block(1, line(span(60, 80, "A Title Set Large"; size = 17, bold = true))),
        block(1, line(span(60, 120, "Ada Lovelace and Alan Turing"))),
        block(1, line(span(60, 200, "1. Introduction"; bold = true))),
        block(1, line(span(60, 220, "Reefs are ancient. Larval recruit-")),
                 line(span(60, 232, "ment is how they persist.")),
                 line(span(75, 244, "A second paragraph starts indented here."))),
        block(1, line(span(200, 270, "B"; font = "CMMIB10"), span(210, 270, " = "), span(222, 270, "∇ψ × ∇θ"; font = "CMSY10"),
                      span(420, 270, "(1.1)"))),
        block(1, line(span(60, 300, "where the fields are as defined in the text above."))),
        header(1), header(2), header(3),
        block(2, line(span(60, 200, "1.1. Motivation"; italic = true, font = "CMTI10"))),
        block(2, line(span(60, 220, "The Cartan-K¨ahler theorem is relevant here."))),
        block(2, line(span(60, 400, "Figure 1. A caption describing the figure contents."))),
        block(3, line(span(60, 200, "References"; bold = true))),
        block(3, line(span(60, 220, "Marsh, B. 1981 Reef growth with rising and falling sea levels."))),
        block(3, line(span(240, 690, "3"))),
    ]
    p = parse_blocks(blocks, sizes)
    kinds = [x.kind for x in p.pieces]
    texts = [x.text for x in p.pieces]
    # arXiv's margin stamp goes; text citing an arXiv paper with its category stays.
    cited = parse_blocks([blocks[1], block(1, line(span(60, 300, "As in arXiv:1706.03762 [cs.CL], attention suffices for this.")))], sizes[1:1])
    @test any(x -> occursin("1706.03762", x.text), cited.pieces) && !any(x -> occursin("2609.00001", x.text), cited.pieces)
    @test !any(t -> occursin("arXiv:2609", t), texts)
    @test !any(t -> occursin("Running head", t), texts)
    @test p.pieces[1].kind == :title && p.pieces[1].text == "A Title Set Large"
    @test :front in kinds
    @test [s.title for s in p.sections] == ["1. Introduction", "1.1. Motivation", "References"]
    @test [s.level for s in p.sections] == [1, 2, 1]
    @test p.sections[2].path == "1. Introduction › 1.1. Motivation"
    paras = [x.text for x in p.pieces if x.kind == :paragraph]
    @test "Reefs are ancient. Larval recruitment is how they persist." in paras
    @test "A second paragraph starts indented here." in paras
    eq = only(x for x in p.pieces if x.kind == :equation)
    @test eq.number == "1.1" && occursin("∇ψ × ∇θ", eq.text)
    @test any(x -> x.kind == :caption && startswith(x.text, "Figure 1."), p.pieces)
    @test any(x -> x.kind == :reference && startswith(x.text, "Marsh"), p.pieces)
    @test any(t -> occursin("Cartan-Kähler", t), texts)
    @test !("3" in texts)

    # Headings in a family's heavier weight named other than Bold, which MuPDF does not mark as bold,
    # set in small capitals a little below the body's size; the same words in the body's weight are text.
    regu(y, t; size = 9.0) = span(60, y, t; size, font = "NimbusRomNo9L-Regu")
    medi(y, t) = span(60, y, t; size = 8.0, font = "NimbusRomNo9L-Medi")
    weights = [block(1, line(medi(100, "I. INTRODUCTION"))),
               block(1, line(regu(120, "Halos are where galaxies form, and their mass is mostly dark.")),
                        line(regu(132, "The rotation of disks constrains how it is spread."))),
               block(1, line(regu(160, "A. Note on the data"))),
               block(2, line(medi(100, "II. THE MODEL"))),
               block(2, line(regu(120, "The model adds one term to the field equations, fixed by the data.")),
                        line(regu(132, "Its strength is set once, for every scale.")))]
    w = parse_blocks(weights, sizes[1:2])
    @test [s.title for s in w.sections] == ["I. INTRODUCTION", "II. THE MODEL"]

    # A journal's front page: its masthead names the journal larger than the title, and a header line
    # cites the paper. The title is the paper's, and the citation is where it appeared.
    front = [
        block(1, line(span(60, 40, "Reef Ecology and Management 87 (2012) 1453–1456"; size = 8))),
        block(1, line(span(60, 70, "Reef Ecology and Management"; size = 20))),
        block(1, line(span(60, 110, "Survey design for shallow reef transects"; size = 15, bold = true))),
        block(1, line(span(60, 150, "R. Hale and B. Marsh"))),
        block(1, line(span(60, 200, "The survey is built from transects, and this paragraph is the body."))),
    ]
    j = parse_blocks(front, sizes[1:1])
    @test K.parsed_title(j) == "Survey design for shallow reef transects"
    @test K.parsed_citation(j) == (; ref = "Reef Ecology and Management 87 (2012) 1453–1456", year = "2012")
    @test K.parsed_citation(p) === nothing
    # A masthead that is a few words of the cited name, and a citation by article number in the
    # running header of every page, which is dropped as page furniture.
    physica = [block(1, line(span(60, 40, "ELSEVIER Physica D 91 (1996) 1-23"; size = 8))),
               block(1, line(span(60, 70, "PHYSICA"; size = 24))),
               block(1, line(span(60, 110, "Larval dispersal on fringing reefs"; size = 15, bold = true))),
               block(1, line(span(60, 200, "Larvae released on the reef flat are carried along the fringe before they settle.")))]
    @test K.parsed_title(parse_blocks(physica, sizes[1:1])) == "Larval dispersal on fringing reefs"
    jcp_header(page) = block(page, line(span(60, 20, "A. Author Journal of Computational Physics 511 (2024) 113052"; size = 8)))
    jcp = [jcp_header(1), block(1, line(span(60, 70, "Journal of Computational Physics"; size = 20))),
           block(1, line(span(60, 110, "A semi-Lagrangian scheme for tidal transport"; size = 15, bold = true))),
           block(1, line(span(60, 200, "We extend a scheme for strongly sheared tidal transport in this paragraph."))),
           (b for page in 2:4 for b in (jcp_header(page), block(page, line(span(60, 200, "More of the body of the paper, on page $page.")))))...]
    @test K.parsed_title(parse_blocks(jcp, repeat(sizes[1:1], 4))) == "A semi-Lagrangian scheme for tidal transport"
end

@zset "layout: headings set apart from the body" begin
    sizes = [(500.0, 700.0) for _ in 1:2]
    # Body text in a serif; enough of it that its size and family are the body's.
    serif(y, t; size = 9.0) = span(60, y, t; size, font = "NimbusRomNo9L-Regu")
    prose(page, y) = block(page, (line(serif(y + 12i, "Transects cross the reef flat from the crest to the lagoon at every site.")) for i in 0:5)...)
    titles(blocks) = [(s.level, s.title) for s in parse_blocks(blocks, sizes).sections]
    headings(blocks) = [x.text for x in parse_blocks(blocks, sizes).pieces if x.kind == :heading]

    # A heading opening a block: in a subset's bold face (".B", which MuPDF does not mark as bold), larger
    # than the body or at its size and wrapped over two lines. The rest of the block is read as text.
    bold(y, t; size = 9.0) = span(60, y, t; size, font = "AdvOT3d287b35.B")
    opening = [prose(1, 100),
               block(1, line(bold(200, "Results"; size = 10.5)), line(serif(212, "Recruitment rose at every site.")),
                        line(serif(224, "It rose most on the crest.")), line(serif(236, "The lagoon followed a year later."))),
               block(1, line(bold(260, "2.1. Settlement of larvae on the crest and")), line(bold(272, "the lagoon")),
                        line(serif(284, "Settlers were counted on tiles.")), line(serif(296, "Tiles were replaced monthly.")),
                        line(serif(308, "Counts were made under a microscope."))),
               block(2, line(bold(100, "Data availability"; size = 10.5)), line(serif(112, "All data are in a public archive."))),
               prose(2, 200)]
    p = parse_blocks(opening, sizes)
    @test titles(opening) == [(1, "Results"), (2, "2.1. Settlement of larvae on the crest and the lagoon"), (1, "Data availability")]
    @test any(x -> x.kind == :paragraph && startswith(x.text, "Recruitment rose at every site."), p.pieces)
    @test any(x -> x.kind == :paragraph && x.text == "All data are in a public archive.", p.pieces)

    # A heading in a sans-serif at the body's size and weight, against a serif body.
    sans(y, t) = span(60, y, t; size = 9.0, font = "NimbusSanL-Regu")
    @test titles([prose(1, 100), block(1, line(sans(200, "2.1 Climate data"))), prose(1, 220)]) == [(2, "2.1 Climate data")]
    # A monospaced line is code, not a heading.
    @test isempty(headings([prose(1, 100), block(1, line(span(60, 200, "2 Load the data"; size = 9.0, font = "Courier"))), prose(1, 220)]))

    # Numbers set off by a bar or a colon; a figure's month labels are not a numbered heading.
    marked = [prose(1, 100), block(1, line(bold(200, "1 | Introduction"))), prose(1, 220),
              block(1, line(bold(300, "2.1 | Study sites"))), block(1, line(bold(320, "J F M A M J J A S O N D"))), prose(1, 340)]
    @test titles(marked) == [(1, "1 | Introduction"), (2, "2.1 | Study sites")]

    # Two headings stacked in one block are two; a bold list item whose sentence runs on is not one,
    # nor is a line the reading sets a point larger than the body.
    stacked = [prose(1, 100), block(1, line(bold(200, "3 Methods")), line(bold(212, "3.1 Study sites")),
                                       line(serif(224, "The sites lie on two reefs.")), line(serif(236, "Both face the trade winds.")))]
    @test titles(stacked) == [(1, "3 Methods"), (2, "3.1 Study sites")]
    listed = [prose(1, 100), block(1, line(bold(200, "1. Collect the samples from each")), line(serif(212, "transect before noon, and")),
                                      line(serif(224, "keep them cool.")), line(serif(236, "Label every bag.")))]
    @test isempty(headings(listed))
    jitter = [prose(1, 100), block(1, line(serif(200, "2. Second, each tile is weighed."; size = 10.0)), line(serif(212, "Weights are kept.")),
                                      line(serif(224, "So are dates.")), line(serif(236, "And sites.")))]
    @test isempty(headings(jitter))
end

@zset "layout: running heads, figure text and captions" begin
    size = (500.0, 700.0)
    body(page, y, text) = block(page, line(span(60, y, text)))
    prose = "Transects across the reef crest were surveyed in each season of the year."
    # Running heads that put the page number on the outer side, below the strict margin but with no
    # text above them, and a page number at the foot.
    head(p) = block(p, line(span(iseven(p) ? 60 : 280, 70, iseven(p) ? "$p A SURVEY OF REEF CRESTS" : "A SURVEY OF REEF CRESTS $p"; size = 8)))
    pages = [b for p in 1:6 for b in ((p == 1 ? () : (head(p),))..., body(p, 120, "$prose Page $p."), block(p, line(span(240, 625, "- $p -"))))]
    texts = [x.text for x in parse_blocks(pages, fill(size, 6)).pieces]
    @test !any(t -> occursin("SURVEY OF REEF CRESTS", t) || occursin(r"^- \d -$", t), texts) && length(texts) == 6
    @test K.running_key("12 A Survey of Reef Crests") == K.running_key("A Survey of Reef Crests | 13") ==
          K.running_key("xiv A Survey of Reef Crests") == "a survey of reef crests"
    # Different heads on facing pages, each on too few pages to count over all of them.
    facing(p) = block(p, line(span(60, 70, iseven(p) ? "Ada Lovelace and Rowan Hale" : "Reef crest transects"; size = 8)))
    short = [b for p in 1:5 for b in ((p == 1 ? () : (facing(p),))..., body(p, 120, "$prose Page $p."))]
    texts = [x.text for x in parse_blocks(short, fill(size, 5)).pieces]
    @test !any(t -> occursin("Rowan Hale", t) || occursin("Reef crest transects", t), texts) && length(texts) == 5
    # A line at the top of one page only is text.
    once = [body(1, 120, "$prose Page 1."), block(2, line(span(60, 70, "Reef crest transects"; size = 8))), body(2, 120, prose)]
    @test any(x -> x.text == "Reef crest transects", parse_blocks(once, fill(size, 2)).pieces)

    # A figure's labels, legend and math lie between the text above it and its caption, and go; the last
    # line of the paragraph above, a block of its own, and a numbered equation above a figure stay.
    fig = [block(1, line(span(60, 100, prose)), line(span(60, 112, prose)), line(span(60, 124, "and the cover of each was recorded"))),
           body(1, 138, "along every transect."),
           block(1, line(span(120, 180, "a b c d"))),
           block(1, line(span(200, 260, "Cover (%)"; size = 7))),
           block(1, line(span(120, 230, "∂C/∂t"; font = "CMMI10"))),
           body(1, 330, "Figure 2. Coral cover on the reef crest, by transect and season."),
           body(1, 360, "Figure 2 shows that the cover was highest where the crest was most exposed to waves."),
           block(2, line(span(60, 100, prose)), line(span(60, 112, prose))),
           block(2, line(span(150, 150, "C = rC(1 − C)"; font = "CMMI10"), span(400, 150, "(3)"))),
           block(2, line(span(120, 200, "e f g h"))),
           body(2, 300, "Fig. 3: Coral cover by depth, after the model of equation (3)."),
           body(2, 330, "TABLE II. Survey sites and their depths."),
           block(2, line(span(60, 360, "Fig. 4"; bold = true), span(95, 360, "Transect positions on the crest."))),
           body(2, 400, "Table 3 lists the sites, with their depths and the seasons they were surveyed in.")]
    p = parse_blocks(fig, fill(size, 2))
    texts = [x.text for x in p.pieces]
    @test !any(t -> t in ("a b c d", "Cover (%)", "∂C/∂t", "e f g h"), texts)
    @test "along every transect." in texts
    @test any(x -> x.kind == :equation && x.number == "3", p.pieces)
    kind(prefix) = only(x.kind for x in p.pieces if startswith(x.text, prefix))
    @test kind("Figure 2.") == kind("Fig. 3:") == kind("TABLE II.") == kind("Fig. 4") == :caption
    @test kind("Figure 2 shows") == kind("Table 3 lists") == :paragraph

    # A numbered equation set over two blocks at the foot of the left column, then the math labels of
    # a figure atop the right one, which the reading puts next: the equation is one piece in its own
    # place, and the labels go with the figure's other text.
    cols = [block(1, line(span(60, 100, prose)), line(span(60, 112, prose))),
            block(1, line(span(80, 600, "a = f(x)"; font = "CMMI10"), span(220, 600, "(7)"))),
            block(1, line(span(100, 616, "∑ exp(x)"; font = "CMMI10"))),
            block(1, line(span(400, 160, "y"; font = "CMMI10"))),
            block(1, line(span(330, 220, "h"; font = "CMMI10"))),
            body(1, 300, "Figure 5: The model, with its state h and output y.")]
    eq = only(x for x in parse_blocks(cols, [size]).pieces if x.kind == :equation)
    @test eq.number == "7" && occursin("∑ exp(x)", eq.text) && !occursin(r"\by\b|\bh\b", eq.text)
    @test eq.bbox[2] >= 600 && eq.bbox[3] < 300
end

@zset "an upload's published record" begin
    page(texts...) = K.ParsedPaper(1, [K.Piece(kind, 1, (0.0, 0.0, 0.0, 0.0), t, 0, 0, "") for (kind, t) in texts], K.Section[])
    work(title; doi = "https://doi.org/10.1234/x") = Dict{String,Any}("doi" => doi, "title" => title, "publication_year" => 1996,
        "authorships" => [Dict("author" => Dict("display_name" => "D. del-Monte-Hale")), Dict("author" => nothing)],
        "primary_location" => Dict("source" => Dict("display_name" => "Physica D")),
        "biblio" => Dict("volume" => "91", "first_page" => "1"),
        "abstract_inverted_index" => Dict("dispersal" => [1], "Larval" => [0]))
    asked = []
    find(; doi = nothing, title = nothing, contact = "") = (push!(asked, something(doi, title));
        doi == "10.1234/x" ? work("Larval dispersal on fringing reefs") : doi == "10.1234/other" ? work("Some other paper") :
        title == "Larval dispersal on fringing reefs" ? work("Larval Dispersal On Fringing Reefs") : nothing)
    # By the DOI on the first page, when the record's title is printed there too.
    r = K.lookup_upload(page((:title, "PHYSICA"), (:front, "Larval dispersal on fringing reefs"), (:footnote, "https://doi.org/10.1234/X.")); find)
    @test r == (; title = "Larval dispersal on fringing reefs", authors = ["D. del-Monte-Hale"], orcids = [nothing], year = "1996", journal = "Physica D",
                journal_ref = "Physica D 91, 1 (1996)", doi = "10.1234/x", abstract = "Larval dispersal")
    @test first(asked) == "10.1234/x"
    # A DOI whose record's title is not on the page is not taken; an exact title is found instead.
    r = K.lookup_upload(page((:title, "PHYSICA"), (:front, "Larval dispersal on fringing reefs"), (:footnote, "doi:10.1234/other")); find)
    @test r.title == "Larval Dispersal On Fringing Reefs"
    @test K.lookup_upload(page((:title, "Nothing known about this one at all")); find) === nothing

    # A publisher's download sheet: the journal's name in large type, the title with a hyphen lost at
    # a line break, and the DOI only on the next page. The journal's own record is never the paper.
    sheet = K.ParsedPaper(2, [K.Piece(:front, 1, (0.0, 0.0, 0.0, 0.0), "Coral Reef Science", 0, 0, ""),
                              K.Piece(:title, 1, (0.0, 0.0, 0.0, 0.0), "REEFNET: a low-cost ISOcompliant reef monitoring network", 0, 0, ""),
                              K.Piece(:footnote, 2, (0.0, 0.0, 0.0, 0.0), "https://doi.org/10.1088/1748-9326/ad6708", 0, 0, "")], K.Section[])
    journal = Dict{String,Any}("doi" => "https://doi.org/10.1088/issn.1748-9326", "title" => "Coral Reef Science",
                               "type" => "paratext", "publication_year" => 2019, "authorships" => [], "biblio" => Dict(),
                               "abstract_inverted_index" => nothing,
                               "primary_location" => Dict("source" => Dict("display_name" => "Coral Reef Science")))
    reefnet = merge(work("REEFNET: a low-cost ISO-compliant reef monitoring network"; doi = "https://doi.org/10.1088/1748-9326/ad6708"),
                  Dict{String,Any}("type" => "article", "publication_year" => 2024))
    sheet_find(; doi = nothing, title = nothing, contact = "") =
        doi == "10.1088/1748-9326/ad6708" ? reefnet : title == "Coral Reef Science" ? journal : nothing
    r = K.lookup_upload(sheet; find = sheet_find)
    @test r.title == "REEFNET: a low-cost ISO-compliant reef monitoring network" && r.year == "2024" && r.doi == "10.1088/1748-9326/ad6708"
    titles_only(; doi = nothing, title = nothing, contact = "") = doi === nothing ? sheet_find(; title) : nothing
    @test K.lookup_upload(sheet; find = titles_only) === nothing                  # not the journal's record
    @test !K.is_paper(journal) && K.is_paper(reefnet) && K.same_title("ISOcompliant reef", "ISO-compliant reef")
    # The PDF's own metadata: a DOI in its Subject, its Title tried first where it reads as one.
    meta = K.ParsedPaper(1, K.Piece[], K.Section[], Dict("Subject" => "Coral Reef Sci. 66 (2024) 105006. doi:10.1088/1748-9326/ad6708",
                                                        "Title" => "REEFNET: a low-cost ISO-compliant reef monitoring network"))
    @test K.page_dois(meta) == ["10.1088/1748-9326/ad6708"] && first(K.title_candidates(meta)) == meta.info["Title"]
    @test isempty(K.title_candidates(K.ParsedPaper(1, K.Piece[], K.Section[], Dict("Title" => "Microsoft Word - draft7.docx"))))
    # A title that is the journal's name is no one's typed title, and is replaced.
    @test K.is_journal_name("PHYSICA", "Physica D: Nonlinear Phenomena") && K.is_journal_name("Journal of Computational Physics", "Journal of Computational Physics")
    @test !K.is_journal_name("Physics of coastal waves", "Physica D")
end

@zset "search defaults" begin
    c = Config()
    @test c.search_layers == [l.name for l in c.layers if l.model == "qwen3-embedding:4b" && !l.trial] && c.search_keyword
    # A trial layer is neither built by a sync nor searched unless chosen.
    t = Config(; layers = [K.default_layers(); Layer(; name = "chunk-trial", model = "nomic-embed-text", unit = :chunk, trial = true)])
    @test all(l -> !l.trial, K.ingest_layers(t)) && !("chunk-trial" in t.search_layers)
    small = [Layer(; name = "a", model = "nomic-embed-text", unit = :chunk)]
    @test Config(; layers = small).search_layers == ["a"]             # no strongest model: every layer
end

@zset "accents" begin
    @test compose_accents("K¨ahler") == "Kähler"
    @test compose_accents("Poincar´e") == "Poincaré"
    @test compose_accents("no accents") == "no accents"
end

@zset "chunking" begin
    para(n, s) = K.Piece(:paragraph, 1, (0.0, 0.0, 0.0, 0.0), repeat("Word. ", n), s, 0, "")
    eqn(s) = K.Piece(:equation, 1, (0.0, 0.0, 0.0, 0.0), "E = mc²", s, 0, "1")
    head(s) = K.Piece(:heading, 1, (0.0, 0.0, 0.0, 0.0), "$s. Heading", s, 1, "$s")
    p = K.ParsedPaper(1, [head(1), para(100, 1), para(100, 1), para(150, 1), eqn(1), head(2), para(20, 2)],
        [K.Section(1, 1, "1", "1. Heading", "1. Heading", 1, 1), K.Section(2, 1, "2", "2. Heading", "2. Heading", 1, 1)])
    cs = chunk_paper(p, "An abstract.")
    @test cs[1].section == 0 && cs[1].text == "An abstract."
    @test all(c.ord == i - 1 for (i, c) in enumerate(cs))
    @test [c.section for c in cs] == [0, 1, 1, 2]
    @test endswith(cs[3].text, "E = mc²")  # the equation stays with the paragraph before it
    @test all(c -> length(c.text) <= CHUNK_MAX + 10, cs)
    soup = K.Piece(:paragraph, 1, (0.0, 0.0, 0.0, 0.0), repeat("p̃1 π 3 ψ2 B + Ã1 − ", 20), 2, 0, "")
    p2 = K.ParsedPaper(1, [head(1), para(20, 1), head(2), soup], p.sections)
    @test [c.section for c in chunk_paper(p2, "")] == [1]  # the symbol soup is dropped
    @test K.prose_fraction("Ordinary words make ordinary prose.") > 0.8
    @test K.prose_fraction("p̃1 π 3 ψ2 B") < 0.2
    long = repeat("A sentence of moderate length goes here. ", 120)
    parts = split_long(long)
    @test length(parts) > 1 && all(x -> length(x) <= CHUNK_MAX, parts)
end

@zset "search helpers" begin
    @test keyword_query("What is the reef crest?") == "\"what\" OR \"is\" OR \"the\" OR \"reef\" OR \"crest\""
    @test keyword_query("?!") == ""
    id = point_id("chunk-x", "c:2609.00001:3")
    @test id == point_id("chunk-x", "c:2609.00001:3") != point_id("chunk-y", "c:2609.00001:3")
    @test occursin(r"^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$", id)
end

@zset "markdown escaping" begin
    esc = Zemi.md_escape
    @test esc("E_k = mv^2 / 2\n  = lim f\n::: x") == "E&#95;k = mv^2 / 2\n  &#61; lim f\n&#58;:: x"
    @test esc("where \$a_1\$ is {{b}}") == "where ``a_1`` is &#123; &#123;b&#125; &#125;"
    # Code spans, in text about code: kept as code, and not broken by an underscore or a brace inside.
    @test esc("builds `edge_scan` and `f(x; a = {{1}})`, not *this*"; code = true) ==
          "builds `edge_scan` and `f(x; a = { {1} })`, not &#42;this&#42;"
    @test esc("as `quoted' here and `there'") == "as &#96;quoted' here and &#96;there'"      # prose: no code spans
    # A summary in Markdown keeps its lists, however bulleted, and its names as code.
    @test esc("Scans the reef.\n\n- `scan(x)` runs it\n* `Grid` holds it\n  + nested\n1. first"; code = true) ==
          "Scans the reef.\n\n- `scan(x)` runs it\n- `Grid` holds it\n  - nested\n1. first"
    # No text reaches the page as Vue's `{{`, once its references are decoded, however the pieces it
    # was escaped in fall: empty math between two braces, or braces on each side of a code span.
    decoded(s) = replace(s, "&#123;" => "{", "&#125;" => "}")
    for text in ("{\$ \${ \$nextTick.constructor('alert(1)')() }\$ \$}", "{\$\$ \$\${ x }\$\$ \$\$}", "{`a`{ x }`b`}")
        @test !occursin("{{", decoded(esc(text))) && !occursin("}}", decoded(esc(text)))
        @test !occursin("{{", decoded(esc(text; code = true)))
    end
    @test esc("cost \$ \$ here") == "cost &#36; &#36; here"                                  # empty math kept as text
    # A code block's fence outlasts any run of backticks in it, indented or not.
    io = IOBuffer()
    K.plain_code(io, "text", "a\n  ```\n<img src=x onerror=alert(1)>\n`````")
    @test String(take!(io)) == "``````text\na\n  ```\n<img src=x onerror=alert(1)>\n`````\n``````\n"
end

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

@zset "a board reads only its own tasks' subtasks and the recent activity" begin
    kb = open_kb(temp_config())
    me = K.person("Rowan")
    K.create_project!(kb, "Board"; key = "BO", by = me)
    for i in 1:5
        K.create_task!(kb, "BO", "Task $i"; status = "ready", subtasks = ["a", "b"], by = me)
    end
    plan(sql, args) = [String(r.detail) for r in K.query(kb, "EXPLAIN QUERY PLAN " * sql, args)]
    board = plan(K.TASK_SELECT * " WHERE t.archived_at IS NULL AND p.key = ?", ("BO",))
    @test !any(contains("SCAN tasks"), board) && any(contains("tasks_parent"), board)
    # Each insert's id comes back from the call that made it, also with reads on other connections.
    ids = fetch.([Threads.@spawn K.create_task!(kb, "BO", "At once $i"; by = me) for i in 1:8])
    @test allunique(ids) && all(r -> K.task(kb, r).activity[1].kind == "created", ids)
    close(kb)
end

@zset "agent steps" begin
    ev(title, input) = Dict("kind" => "tool_use", "data" => Dict("call" => Dict("title" => title, "rawInput" => input)))
    step(title, input) = K.agent_step(ev(title, input)).says
    @test step("mcp__kaimon__slate_add_cell", Dict("id" => "setup", "kind" => "code")) == "adding a code cell `setup`"
    @test step("mcp__kaimon__slatembse_run", Dict("cell" => "fig")) == "running cell `fig`"
    @test step("mcp__kaimon__slate_run", Dict("cell" => "")) == "running the notebook"
    @test step("mcp__kaimon__slate_edit_cell", Dict("cell" => "b20")) == "changing cell `b20`"
    @test step("Read", Dict("file_path" => "/x/paper.pdf", "pages" => "1-20")) == "reading the paper (pages 1-20)"
    @test step("mcp__kaimon__slate_pkg", Dict("notebook" => "n")) == "checking the notebook's packages"
    @test step("mcp__kaimon__slate_pkg", Dict("packages" => ["CairoMakie"])) == "adding packages: CairoMakie"
    @test K.agent_step(Dict("kind" => "assistant_text", "data" => Dict())) === nothing
    # The notebook a Slate tool answered with an address for, from the agent's log of events.
    home = mktempdir()
    mkpath(joinpath(home, "kaimon", "agents"))
    write(joinpath(home, "kaimon", "agents", "a1.events.jsonl"),
          K.JSON.json(Dict("kind" => "tool_result", "data" => Dict("text" => "Serving /x/computed-1.jl at http://127.0.0.1:8765/n/computed_1"))) * "\n" *
          K.JSON.json(Dict("kind" => "assistant_text", "data" => Dict("text" => "see http://127.0.0.1:9/n/not_a_tool"))) * "\n")
    @test withenv(() -> K.agent_urls("a1"), "XDG_CACHE_HOME" => home) == ["http://127.0.0.1:8765/n/computed_1"]
    # The service's own Kaimon logs them in its cache, which it is told of.
    @test withenv(() -> K.agent_urls("a1"), "KAIMON_CACHE_DIR" => joinpath(home, "kaimon"), "XDG_CACHE_HOME" => mktempdir()) ==
          ["http://127.0.0.1:8765/n/computed_1"]
    # A call is named as it starts, before its inputs are written, and looking up a tool is not a step.
    @test K.agent_step(Dict("kind" => "tool_use", "data" => Dict("call" => Dict("title" => "Write", "rawInput" => nothing)))).says == "writing"
    @test K.agent_step(Dict("kind" => "tool_use", "data" => Dict("call" => Dict("title" => "ToolSearch")))) === nothing
    @test step("Write", Dict("file_path" => "/c/files/recruits.svg")) == "drawing a figure"
    @test step("Write", Dict("file_path" => "/c/files/explorer.html")) == "building a page"
end

@zset "authors" begin
    @test author_key("Dana Iles") == author_key("D. Iles") == author_key("Iles, Dana") == "iles|d"
    @test author_key("Håkon M. Lind") == "lind|h" && author_key("Jan van der Berg") == "van der berg|j"
    @test author_key("{Reef Survey Team}") == author_key("the Reef Survey team") == "reef survey team|"
    @test K.author_matches("Dana Iles", "d il") && K.author_matches("Håkon Lind", "hakon") && !K.author_matches("Dana Iles", "marsh")
    kb = open_kb(temp_config())
    add_papers!(kb, ["2609.00001", "2609.00002", "2609.00003"])
    for (id, who, when) in (("2609.00001", ["Dana Iles", "Beatrice J. Marsh"], "2022-01-01"),
                            ("2609.00002", ["D. Iles", "B. Marsh", "C. Okafor"], "2023-01-01"),
                            ("2609.00003", ["Cyrus\u00a0Okafor"], "2024-01-01"))
        K.execute!(kb, "UPDATE papers SET title = ?, authors = ?, published = ? WHERE doc_id = ?", ("Paper $id", K.JSON.json(who), when, id))
    end
    people = authors(kb)
    di = only(a for a in people if a.key == "iles|d")
    @test di.name == "Dana Iles" && Set(di.variants) == Set(["Dana Iles", "D. Iles"])
    @test di.papers == ["2609.00002", "2609.00001"]                       # newest first
    @test first(di.coauthors).name == "Beatrice J. Marsh" && first(di.coauthors).count == 2
    co = only(a for a in people if a.key == "okafor|c")
    @test co.papers == ["2609.00003", "2609.00002"] && Set(co.variants) == Set(["Cyrus Okafor", "C. Okafor"])   # a non-breaking space is a space
    listed = K.format_paper_list(kb, "", "", 30; author = "iles")
    @test occursin("2 paper(s)", listed) && !occursin("2609.00003", listed)
    @test Dict("name" => "D. Iles", "key" => "name:D. Iles") in K.paper_json(K.site_paper(kb, "2609.00002"; related = false))["authors"]
    close(kb)
end

@zset "author identities and co-publication visibility" begin
    x = "https://orcid.org/0000-0002-1694-233X" # example from ORCID's checksum documentation
    @test K.orcid_uri("0000-0002-1694-233x") == K.orcid_uri(replace(x, "https:" => "http:")) == x
    @test all(isnothing ∘ K.orcid_uri, (nothing, "", "0000-0002-1694-2330", x * "?next=other", "https://elsewhere.test/0000-0002-1694-233X"))
    name = "Example Author"
    work = Dict("authorships" => [Dict("author" => Dict("display_name" => name, "orcid" => x)),
                                   Dict("raw_author_name" => "E. Author", "raw_orcid" => x, "author" => Dict("display_name" => name))],
                "primary_location" => nothing, "biblio" => nothing, "publication_year" => nothing, "title" => "Example",
                "doi" => nothing, "abstract_inverted_index" => nothing)
    rec = K.work_record(work)
    @test rec.authors == [name, "E. Author"] && rec.orcids == [nothing, x]
    stored = K.stored_orcids(rec.authors, rec.orcids)
    @test K.byline_ids(rec.authors, stored) == [nothing, x]
    @test all(isnothing, K.byline_ids(reverse(rec.authors), stored))
    kb = open_kb(temp_config())
    K.ensure_roles!(kb)
    reader = K.add_test_account!(kb, "Graph Reader"; roles = ["Reader"])
    curator = K.add_test_account!(kb, "Graph Curator"; roles = ["Curator"])
    who(id) = K.account_caller(kb, id, :session)
    ids = ["2609.00101", "2609.00102", "2609.00103"]
    add_papers!(kb, ids)
    for id in ids
        K.execute!(kb, "UPDATE papers SET metadata_at = ?, authors = ?, author_orcids = ? WHERE doc_id = ?",
                   (K.now_iso(), K.JSON.json(rec.authors), stored, id))
    end
    K.set_document_access!(kb, ids[2], "private"; holder = curator)
    K.set_document_access!(kb, ids[3], "projects")
    K.create_project!(kb, "Consortium"; key = "CO", owner = curator, by = K.person("Curator"))
    K.link_document!(kb, ids[3], "CO")
    @test [p.id for p in K.author_publications(kb)] == [ids[1]]
    api(c) = K.handle(kb, K.HTTP.Request("GET", "/api/author-publications"), c)
    read = api(who(reader))
    @test read.status == 200 && K.HTTP.header(read, "Cache-Control") == "no-store"
    @test [p["id"] for p in K.JSON.parse(String(read.body))] == [ids[1]]
    @test Set(p.id for p in K.author_publications(kb, who(curator))) == Set(ids)
    edit(id, value, old; caller = who(curator), signature = name) = K.handle(kb, K.HTTP.Request("POST", "/api/author-orcid",
        ["Content-Type" => "application/json"], K.JSON.json(Dict("paper" => id, "position" => 1, "name" => signature,
        "orcid" => value, "previous" => old))), caller)
    @test edit(ids[1], x, nothing; caller = who(reader)).status == 403
    K.set_roles!(kb, reader, ["Curator"])
    @test edit(ids[2], x, nothing; caller = who(reader)).status == 404
    @test edit(ids[1], x, nothing; signature = "Elsewhere").status == 409
    @test edit(ids[1], "0000-0002-1694-2330", nothing).status == 400
    @test edit(ids[1], x, nothing).status == 200
    @test edit(ids[1], "", nothing).status == 409
    @test only(K.author_publications(kb)).authors[1].orcid == x
    @test edit(ids[1], "", x).status == 200
    @test isnothing(only(K.author_publications(kb)).authors[1].orcid)
    corrected = K.scalar(kb, "SELECT author_orcids FROM papers WHERE doc_id = ?", (ids[1],))
    @test K.byline_ids(rec.authors, K.refreshed_orcids(rec.authors, [x, x], corrected)) == [nothing, x]
    close(kb)
end

@zset "missing papers" begin
    ref(text; kw...) = Reference(; text, kw...)
    @test K.work_key(ref("x"; arxiv = "1412.6980", doi = "10.1/y")) == "arxiv:1412.6980"
    @test K.work_key(ref("x"; doi = "10.1063/1.4920931")) == "doi:10.1063/1.4920931"
    @test K.work_key(ref("A. H. Marsh, Ecol. Lett. 22, 032505 (2015).")) == "ref:2015:22:32505"
    @test K.work_key(ref("Marsh, A. H. 2015 Ecol. Lett. 22, 032505")) == "ref:2015:22:32505"      # the same work, another style
    @test K.work_key(ref("A. Author, A book (2015).")) === nothing                                 # too little to group by
    citing = ["p1" => [ref("Okafor, Cy (2014) arXiv:1412.6980"; arxiv = "1412.6980"),
                       ref("A. H. Marsh, Ecol. Lett. 22, 032505 (2015)."),
                       ref("In the knowledge base"; arxiv = "2401.00001", cites = "2401.00001")],
              "p2" => [ref("C. P. Okafor and J. Lind, Anneal: a method for stochastic search, arXiv:1412.6980 (2014)"; arxiv = "1412.6980"),
                       ref("In the knowledge base"; arxiv = "2401.00001", cites = "2401.00001")],
              "p3" => [ref("Marsh, A. H. 2015 Ecol. Lett. 22, 032505"), ref("Cited once, 2020, 12, 345")]]
    works = cited_works(citing)
    @test [w.key for w in works] == ["arxiv:1412.6980", "ref:2015:22:32505"]   # cited twice; matched and once-cited left out
    @test works[1].cited_by == ["p1", "p2"] && startswith(works[1].text, "C. P. Okafor")          # the fuller reference
    @test length(cited_works(citing; min_cited = 1)) == 3
    # Cited by DOI in one paper and by journal and page alone in another: one work, cited twice.
    review = cited_works(["p1" => [ref("P. Iles, Rep. Prog. Phys. 77, 087001 (2014), doi:10.1088/0034-4885/77/8/086901"; doi = "10.1088/0034-4885/77/8/086901")],
                          "p2" => [ref("Iles, P. 2014 Theory of reef resilience. Rep. Prog. Phys. 77, 087001.")]])
    @test only(review).key == "doi:10.1088/0034-4885/77/8/086901" && only(review).cited_by == ["p1", "p2"]

    # Works cited only by DOI, looked up on arXiv once, then offered by their arXiv id; one the
    # knowledge base holds already is not missing.
    kb = open_kb(temp_config())
    add_papers!(kb, ["2108.03771"])
    asked = String[]
    lookup(dois, contact) = (append!(asked, dois); Dict("10.1/a" => "2108.03771", "10.1/b" => "2201.00001", "10.1/c" => nothing))
    @test find_on_arxiv!(kb, ["10.1/A", "10.1/b", "10.1/c", "10.1/d"]; lookup) == 2
    @test find_on_arxiv!(kb, ["10.1/a", "10.1/e"]; lookup) == 0 && asked[end] == "10.1/e"   # asked once
    works = [CitedWork(; key = "doi:10.1/$x", doi = "10.1/$x", text = x, cited_by = ["p1", "p2"]) for x in ("a", "b", "c")]
    @test [(w.key, w.arxiv) for w in K.on_arxiv(kb, works)] == [("doi:10.1/b", "2201.00001"), ("doi:10.1/c", nothing)]
    @test K.on_arxiv(kb, [CitedWork(; key = "arxiv:2108.03771", arxiv = "2108.03771", text = "held")]) == []
    close(kb)
    # Where OpenAlex says a work is posted, read as an arXiv id.
    m(url) = parse_arxiv_id(url).id
    @test m("http://arxiv.org/abs/2108.03771") == "2108.03771" && m("https://doi.org/10.48550/arxiv.2108.03771") == "2108.03771"
    @test m("https://arxiv.org/abs/solv-int/9901001v2") == "solv-int/9901001"
end

@zset "paper of the day" begin
    # Where a figure is: above its caption, down to the nearest paragraph above it; labels inside a
    # figure (short text, or long text read as an equation or footnote) do not bound it.
    b(kind, page, x0, y0, x1, y1, text) = (; kind, page, x0, y0, x1, y1, text)
    blocks = [b("caption", 2, 72.0, 300.0, 520.0, 340.0, "Figure 3 follows the currents across the reef, read as a caption."),
              b("paragraph", 3, 72.0, 70.0, 520.0, 140.0, repeat("A paragraph of the paper's text. ", 4)),
              b("paragraph", 3, 120.0, 200.0, 130.0, 210.0, "x"),
              b("equation", 3, 80.0, 220.0, 500.0, 300.0, repeat("Z φ · N FP/2π = 0.000 ", 4)),
              b("footnote", 3, 400.0, 310.0, 500.0, 330.0, repeat("initial optimized ", 4)),
              b("caption", 3, 72.0, 400.0, 520.0, 430.0, "Figure 3. Coral cover across the reef."),
              b("caption", 4, 300.0, 300.0, 520.0, 320.0, "Fig. 4: a narrow one."),
              b("paragraph", 4, 300.0, 100.0, 520.0, 200.0, repeat("Column text that sits above the figure. ", 3)),
              b("paragraph", 4, 72.0, 250.0, 290.0, 290.0, repeat("The other column, beside it. ", 3))]
    r = K.figure_region(blocks, "Figure 3")
    @test r.page == 3 && (r.y0, r.y1) == (142.0, 398.0) && (r.x0, r.x1) == (72.0, 520.0) && startswith(r.caption, "Figure 3.")  # the caption, not the paragraph
    n = K.figure_region(blocks, "Figure 4")
    @test n.page == 4 && (n.x0, n.x1) == (294.0, 526.0) && n.y0 == 202.0               # its column, not the one beside it
    @test K.figure_region(blocks, "Figure 9") === nothing
    # A table below its caption runs past its row of column names, however wordy, to the heading below.
    tbl = [b("caption", 5, 72.0, 70.0, 520.0, 100.0, "Table 1: Costs of the methods compared, per step and in all."),
           b("paragraph", 5, 90.0, 115.0, 500.0, 135.0, "Method Cost per Step Sequential Steps Longest Path Between Any Two Points"),
           b("paragraph", 5, 90.0, 140.0, 450.0, 150.0, "Direct O(n) O(1) O(1)"),
           b("heading", 5, 72.0, 200.0, 220.0, 210.0, "3.5 The next section"),
           b("paragraph", 5, 72.0, 220.0, 520.0, 300.0, repeat("The paper's text goes on, in sentences. ", 4))]
    t = K.figure_region(tbl, "Table 1")
    @test t.page == 5 && (t.y0, t.y1) == (102.0, 198.0)
    @test K.figure_key("Fig. 2b") == ("figure", "", 2) && K.figure_key("Table II.") == ("table", "", 2)
    @test K.figure_key("3") == ("figure", "", 3) && K.figure_key("FIGURE 12: the reef") == ("figure", "", 12)
    @test K.figure_key("the reef") === nothing && K.figure_key("Map C.") === nothing   # a drawing's number is in digits
    # Figures numbered in series of their own: by letter, by what they are, by what qualifies them.
    @test K.figure_key("Fig. S2") == ("figure", "s", 2) && K.figure_key("Table A1") == ("table", "a", 1)
    @test K.figure_key("Annex, sheet S1") == K.figure_key("Sheet S1") == ("figure", "sheet s", 1)
    @test K.figure_key("Supplementary Figure 3") == ("figure", "supplementary", 3) && K.figure_key("Plate 4") == ("figure", "plate", 4)
    @test occursin(r"^\d{4}-\d{2}-\d{2}$", K.utc_today())

    # The judge reads the best placed new papers together; the pick comes from those it promoted.
    asked = String[]
    port = 19000 + rand(0:999)
    chat = K.HTTP.serve!("127.0.0.1", port) do req
        K.HTTP.URI(req.target).path == "/v1/models" && return K.HTTP.Response(200, "{}")
        prompt = string(K.JSON.parse(String(req.body))["messages"][end]["content"])
        push!(asked, prompt)
        reply = occursin("New papers:", prompt) ?
            Dict("papers" => filter(p -> occursin("[$(p["id"])]", prompt),         # those it was given
                                    [Dict("id" => "2610.00001", "relevance" => 3, "reason" => "A reef survey design."),
                                     Dict("id" => "2610.00002", "relevance" => 1, "reason" => "Tangential.")])) :
            Dict("id" => match(r"Candidates:\n\n\[([^\]]+)\]", prompt)[1], "why" => "It bears on the reef study.", "relevance" => 1)
        K.HTTP.Response(200, K.JSON.json(Dict("choices" => [Dict("message" => Dict("content" => K.JSON.json(reply)))])))
    end
    try
        s = Summarizer(; name = "judge-t", url = "http://127.0.0.1:$port/v1", model = "m")
        kb = open_kb(temp_config(; layers = Layer[], summarizers = [s], summarizer = "judge-t", code_summarizer = "judge-t", judge = "judge-t"))
        for (id, score) in (("2610.00001", 0.7), ("2610.00002", 0.6))
            K.execute!(kb, "INSERT INTO watch (doc_id, title, authors, abstract, published, category, score, area, area_score, nearest, found_at) VALUES (?, ?, '[]', 'About it.', '2026-10-01', 'physics.ao-ph', ?, 'Corals', 0.5, '[]', ?)",
                       (id, "Paper $id", score, K.now_iso()))
        end
        @test judge_watched!(kb; batch = 1) == 2 && length(asked) == 2                # every paper, a batch at a time
        @test occursin("Paper 2610.00002", asked[end]) && occursin(kb.config.group.description, asked[end])
        @test judge_watched!(kb) == 0                                              # judged once
        @test [(w.id, w.relevance) for w in watched(kb)] == [("2610.00001", 3), ("2610.00002", 1)]
        @test [c.id for c in K.daily_candidates(kb)] == ["2610.00001"]             # only the promoted, no unread papers yet
        p = pick_daily!(kb; day = "2026-10-02")
        @test p.id == "2610.00001" && p.source == "new" && occursin("Candidates:", asked[end])
        @test p.relevance == 3                                                      # the judge's rating of the new paper, kept
        @test isempty(K.daily_candidates(kb))                                       # picked once, not again
        # A library paper is rated as it is picked.
        add_papers!(kb, ["2401.00003"])
        K.execute!(kb, "UPDATE papers SET title = 'Unread' WHERE doc_id = '2401.00003'")
        lib = pick_daily!(kb; day = "2026-10-03")
        @test lib.id == "2401.00003" && lib.source == "library" && lib.relevance == 1
        @test K.scalar(kb, "SELECT relevance FROM daily WHERE day = '2026-10-03'") == 1
        K.execute!(kb, "DELETE FROM daily WHERE day = '2026-10-03'")
        @test_throws "can only have its paper analysed again" K.start_daily(kb; day = "2026-10-01")

        # The pages: the day's paper, its figures and its analysis, citations as links and mathematics as
        # written; a figure not cut is left out; each day has its page, linked to the days either side.
        add_papers!(kb, ["2610.00001", "2401.00001"])
        K.execute!(kb, "UPDATE papers SET title = 'A library paper' WHERE doc_id = '2401.00001'")
        figs = K.JSON.json([Dict("label" => "Figure 3", "why" => "The main result.", "file" => "2610-00001-1.png"),
                            Dict("label" => "Figure 9", "why" => "Not found.")])
        K.execute!(kb, """UPDATE daily SET status = 'done', analysis = ?, figures = ?, computable = ? WHERE day = '2026-10-02'""",
                   ("## What it does\nIt builds on [arXiv:2401.00001; arXiv:2999.00001], with {{ x }} < 1 where \$\\beta < 1\$.\n\n```math\n\\kappa = \\{a\\} < 2\n```\n",
                    figs, K.JSON.json(Dict("tractable" => true, "idea" => "Evaluate the scaling."))))
        K.execute!(kb, "INSERT INTO daily (day, doc_id, source, why, status, analysis, figures, computable, picked_at) VALUES ('2026-10-01', '2401.00001', 'library', 'Earlier.', 'done', 'Text.', '[]', '{}', ?)", (K.now_iso(),))
        # The landing page shows the latest day; each day's page is made from a template and its data file.
        days = K.daily_pages(kb, dailies(kb))
        pages, data = Dict(days.pages), Dict(days.data)
        @test Set(keys(pages)) == Set(["daily.md", "daily/2026-10-02/index.md", "daily/2026-10-01/index.md"])
        @test occursin("<KBDayPage latest />", pages["daily.md"]) && pages["daily/2026-10-01/index.md"] == K.template_markdown("daily")
        main = data["2026-10-02/index"]
        @test [f["label"] for f in main["figures"]] == ["Figure 3"]                   # one without a file is left out
        # A pick the analysis never mentions comes first; the analysis's sections under the paper's heading.
        @test main["analysis"][1] == Dict("figure" => 0) && startswith(main["analysis"][2]["text"], "### What it does")
        # For agents: the latest day's paper with its analysis and figures, or another day's, and the days with one.
        latest = K.format_daily(kb)
        @test startswith(latest, "Paper of the day, 2026-10-02: ") && occursin("## Analysis", latest) && occursin("- Figure 3", latest)
        @test occursin("- 2026-10-01: A library paper (arXiv:2401.00001)", latest)
        @test startswith(K.format_daily(kb, "2026-10-01"), "Paper of the day, 2026-10-01: A library paper")
        # Its relevance heads its page, as rated when picked; a day without one shows none.
        @test main["relevance"] == Dict("level" => 3, "label" => "central", "note" => "")
        @test occursin("Relevance to the group: 3 of 3, central", latest)
        @test data["2026-10-01/index"]["relevance"] === nothing && !occursin("Relevance", K.format_daily(kb, "2026-10-01"))
        # Once the paper is classified, the rating from its full text stands instead.
        K.execute!(kb, "INSERT INTO classifications VALUES (?, 'judge-t', 'm', ?, ?)",
                   (K.paper_id(kb, "2610.00001"), K.JSON.json(Dict("relevance" => 2, "relevance_note" => "Touches the reef work.")), K.now_iso()))
        @test Dict(K.daily_pages(kb, dailies(kb)).data)["2026-10-02/index"]["relevance"] ==
              Dict("level" => 2, "label" => "related", "note" => "Touches the reef work.")
        @test occursin("Relevance to the group: 2 of 3, related. Touches the reef work.", K.format_daily(kb))
        # The paper's page says it was the paper of the day, linking to that day.
        K.record_arrival!(kb, K.paper_id(kb, "2610.00001"), "daily")
        post = only(p for p in K.paper_json(K.site_paper(kb, "2610.00001"; related = false))["posts"] if p["source"] == "daily")
        @test post["day"] == "2026-10-02" && post["where"] == "Picked as paper of the day" && post["on"] == "2 October 2026"
        K.execute!(kb, "DELETE FROM classifications")
        # From a service, with the addresses of the day's page and its figures, to link to.
        linked = K.format_daily(kb; site = "https://kb.example.org")
        @test occursin("Page: https://kb.example.org/kb/daily/2026-10-02/", linked)
        @test occursin("  Image: https://kb.example.org/api/daily/2026-10-02/2610-00001-1.png", linked) && !occursin("Page: ", latest)
        figure(target) = K.respond_local(kb, K.HTTP.Request("GET", target))
        mkpath(K.figures_dir(kb.config, "2610.00001"))
        write(joinpath(K.figures_dir(kb.config, "2610.00001"), "2610-00001-1.png"), UInt8[0x89, 0x50, 0x4e, 0x47])
        @test figure("/api/daily/2026-10-02/2610-00001-1.png").body == UInt8[0x89, 0x50, 0x4e, 0x47]
        @test figure("/api/daily/2026-10-02/nothing.png").status == 404 && figure("/api/daily/2026-10-02/..%2Fx.png").status == 404
        # And the figures' images, as cut, in that order: those whose files are here.
        mkpath(K.figures_dir(kb.config, "2610.00001"))
        write(joinpath(K.figures_dir(kb.config, "2610.00001"), "2610-00001-1.png"), UInt8[0x89, 0x50, 0x4e, 0x47])
        @test [(f.bytes, f.type) for f in K.daily_figures(kb)] == [(UInt8[0x89, 0x50, 0x4e, 0x47], "image/png")]
        @test isempty(K.daily_figures(kb, "2026-10-01"))
        @test startswith(K.format_daily(kb, "2026-09-30"), "No paper of the day on 2026-09-30. Days with one: 2026-10-02, 2026-10-01")
        @test K.daily_json(dailies(kb)) == [Dict("day" => "2026-10-02", "id" => "2610.00001", "title" => "Paper 2610.00001"),
                                            Dict("day" => "2026-10-01", "id" => "2401.00001", "title" => "A library paper")]
        # Its citations link to the papers' pages (or arXiv); its mathematics stays as written, for the page to render.
        text = main["analysis"][2]["text"]
        @test occursin("([A library paper](/kb/papers/2401-00001); [arXiv:2999.00001](https://arxiv.org/abs/2999.00001))", text)
        @test occursin("{{ x }} < 1 where \$\\beta < 1\$", text) && occursin("```math\n\\kappa = \\{a\\} < 2\n```", text)
        @test main["idea"] == "Evaluate the scaling."
        @test main["before"] == Dict("day" => "2026-10-01", "title" => "A library paper") && main["after"] === nothing
        @test data["2026-10-01/index"]["after"]["day"] == "2026-10-02"
        # A paper's notebooks: made by the agent, attached by someone, or found in its folder (from a
        # clone); each shown on its day's page and its own, with a link to download it.
        docs = kb.config.content_dir
        try
            nbdir = mkpath(joinpath(docs, "notebooks", "papers", "2610-00001"))
            write(joinpath(nbdir, "computed-1.jl"), "#%% md id=a\n@md\"\"\"\n# Equivalent reefs\n\"\"\"\n")
            K.execute!(kb, "INSERT INTO notebooks (doc_id, path, kind, title, status, summary, idea, started_at) VALUES ('2610.00001', 'notebooks/papers/2610-00001/computed-1.jl', 'agent', 'Equivalent reefs', 'done', 'It computes them.', 'Evaluate Eq. 3.6\nfor the fore reef, with \$\\bar\\eta < 0\$.', ?)", (K.now_iso(),))
            K.execute!(kb, "INSERT INTO notebooks (doc_id, path, kind, status, started_at) VALUES ('2610.00001', 'notebooks/papers/2610-00001/computed-2.jl', 'agent', 'failed: no', ?)", (K.now_iso(),))
            rel = add_notebook!(kb, "2610.00001", "#%% code id=x\n1 + 1\n"; name = "My Scan!.jl", title = "A scan", added_by = "Ada")
            @test rel == "notebooks/papers/2610-00001/my-scan.jl"
            @test add_notebook!(kb, "2610.00001", "x"; name = "My Scan!.jl") == "notebooks/papers/2610-00001/my-scan-2.jl"   # a name taken gets a number
            # Unique across the papers too, as the site shows each notebook under its name alone.
            @test add_notebook!(kb, "2401.00001", "x"; name = "My Scan!.jl") == "notebooks/papers/2401-00001/my-scan-3.jl"
            @test basename(K.free_notebook_file(kb, K.notebook_dir(kb.config, "2401.00001"), "computed"; numbered = true)) == "computed-3.jl"
            write(joinpath(nbdir, "from-a-clone.jl"), "#%% md id=a\n@md\"\"\"\n# Shared work\n\"\"\"\n")
            nbs = paper_notebooks(kb, "2610.00001")
            @test [(n.title, n.kind) for n in nbs][1:3] == [("Equivalent reefs", "agent"), ("A scan", "upload"), ("my scan 2", "upload")]
            @test ("Shared work", "shared") in [(n.title, n.kind) for n in nbs] && !any(n -> endswith(n.path, "computed-2.jl"), nbs)
            @test [s.status for s in K.notebook_states(kb, "2610.00001")][1:2] == ["done", "failed: no"]
            # The paper's page lists them; each has a page of its own under the paper's, which the day links to.
            listed = Dict(K.daily_pages(kb, dailies(kb)).data)["2026-10-02/index"]["notebooks"]
            @test any(n -> (n["title"], n["page"], n["by"], n["summary"]) == ("Equivalent reefs", "computed-1", "made by an agent", "It computes them."), listed)
            @test any(n -> n["title"] == "A scan" && n["by"] == "added by Ada", listed)
            listed = K.paper_json(K.site_paper(kb, "2610.00001"; related = false); notebooks = nbs)["notebooks"]
            @test any(n -> n["title"] == "Shared work" && n["page"] == "from-a-clone" && n["by"] == "added", listed)
            @test any(n -> n["title"] == "A scan" && n["by"] == "added by Ada", listed)
            nbpage = K.notebook_page(first(nbs), "2610.00001", "Paper 2610.00001")
            @test occursin("<p><em>A notebook from <a href=\"../2610-00001\">Paper 2610.00001</a>, made by an agent.</em></p>", nbpage)
            @test occursin("<KBDownload src=\"/notebooks/papers/2610-00001/computed-1.jl\">", nbpage)
            @test occursin("```@slate ../../../../notebooks/papers/2610-00001/computed-1.jl\n```", nbpage)
            @test withenv(() -> !occursin("@slate", K.notebook_page(first(nbs), "2610.00001", "P")), "ZEMI_SITE_NOTEBOOKS" => "0")
            @test occursin("**Asked to compute:**\n\n> Evaluate Eq. 3.6\n> for the fore reef, with ``\\bar\\eta < 0``.", nbpage)   # the prompt, its math as math
            @test !occursin("Asked to compute", K.notebook_page(nbs[2], "2610.00001", "P"))             # an attached one has none
            @test "mcp__kaimon__slate_run" in K.notebook_tools() && !any(startswith("Read"), K.notebook_tools())
            @test withenv(() -> "mcp__kaimon__slatembse_open" in K.notebook_tools(), "ZEMI_NOTEBOOK_HUB" => "slatembse")
            p = K.notebook_prompt("x.jl", "", "slatembse"; others = ["Equivalent reefs"])
            @test occursin("mcp__kaimon__slatembse_", p) && occursin("Decide what in the paper", p) && occursin("Compute something they do not", p)
        finally
        end
        close(kb)
    finally
        close(chat)
    end
end

@zset "citation keys" begin
    kb = open_kb(temp_config())
    K.execute!(kb, """INSERT INTO papers (doc_id, title, authors, published, metadata_at, added_at, kind) VALUES
        ('2401.00001', 'Engines', '["Ada Lovelace"]', '2024-01-01', '2024-01-01', '2024-01-01', 'paper'),
        ('doc-aaaaaaaaaa', 'The engines of Mars', '["Ada Lovelace", "Bea Bard"]', '2024-05-01', '2024-05-01', '2024-05-01', 'paper'),
        ('doc-bbbbbbbbbb', 'Engines, again', '["Lovelace, Ada"]', '2024-06-01', '2024-06-01', '2024-06-01', 'paper'),
        ('doc-cccccccccc', 'A handbook of looms', '[]', '', '2024-06-01', '2024-06-01', 'paper'),
        ('doc-dddddddddd', 'Über Webstühle', '["Jörg Müller"]', '2023-01-01', '2023-01-01', '2023-01-01', 'paper'),
        ('rec-x-heron-migration-md-0c7918fd', 'Heron migration', '[]', '2026-11-14', '2026-11-14', '2026-11-14', 'record'),
        ('rec-y-heron-migration-md-11111111', 'Heron migration', '[]', '2025-03-02', '2025-03-02', '2025-03-02', 'record'),
        ('rec-z-heron-migration-md-22222222', 'Heron migration', '[]', '2025-03-02', '2025-03-02', '2025-03-02', 'record')""")
    key(id) = K.cite_key(kb, id)
    @test key("2401.00001") == "arXiv:2401.00001"                                     # a paper on arXiv: as ever
    @test key("doc-aaaaaaaaaa") == "lovelace2024engines"                              # surname, year, first word that says something
    @test key("doc-bbbbbbbbbb") == "lovelace2024engines-2"                            # taken; the year is in it already
    @test key("doc-cccccccccc") == "handbook-looms"                                   # no author: its title
    @test key("doc-dddddddddd") == "muller2023uber"                                   # accents dropped
    @test key("rec-x-heron-migration-md-0c7918fd") == "heron-migration"               # a note, as it is named
    @test key("rec-y-heron-migration-md-11111111") == "heron-migration-2025"          # taken: its year
    @test key("rec-z-heron-migration-md-22222222") == "heron-migration-2"
    @test key("doc-nothing-here") == "doc-nothing-here"                               # not in the knowledge base
    # Kept once given: a title edited later does not change it.
    K.execute!(kb, "UPDATE papers SET title = 'Bird counts' WHERE doc_id = 'rec-x-heron-migration-md-0c7918fd'")
    @test key("rec-x-heron-migration-md-0c7918fd") == "heron-migration"
    # The bibliography is keyed so, and asked for by a key or an id.
    bib = bibliography(kb)
    @test occursin("@misc{heron-migration,", bib) && occursin("@misc{lovelace2024engines,", bib)
    @test occursin("{lovelace2024engines,", bibliography(kb; keys = ["lovelace2024engines"]))
    @test occursin("{heron-migration,", bibliography(kb; keys = ["rec-x-heron-migration-md-0c7918fd"]))
    close(kb)
end

@zset "bibliography" begin
    kb = open_kb(temp_config())
    add_papers!(kb, ["2609.00001"])
    K.execute!(kb, """UPDATE papers SET title = 'Reef & lagoon', authors = '["Ada Lovelace", "Reef Survey Team"]',
                      published = '2026-09-01', primary_category = 'physics.ao-ph'""")
    K.execute!(kb, """INSERT INTO papers (doc_id, title, authors, added_at, kind)
                      VALUES ('doc-0123456789', 'A handbook', '[]', '2026-10-01', 'paper'),
                             ('code-0123456789', 'A codebase', '[]', '2026-10-01', 'code')""")
    bib = bibliography(kb)
    @test startswith(bib, "% The documents of the knowledge base: 2 entries.")
    @test occursin("@article{arXiv:2609.00001,", bib) && occursin("author = {Lovelace, Ada and {Reef Survey Team}}", bib)
    @test occursin("title = {{Reef \\& lagoon}}", bib) && occursin("url = {https://arxiv.org/abs/2609.00001}", bib)
    @test occursin("@misc{handbook,\n  title = {{A handbook}},\n}", bib)   # an upload: a key from its title, no arXiv fields
    @test !occursin("code-", bib) && !occursin("docpage", bib)                # no codebases; no docs-site paths
    @test occursin("docpage = {kb/papers/2609-00001.md}", bib_entry(kb, "2609.00001"))
    # In prose: a preprint in its arXiv record; an upload with no authors or date, led by its title, at its page here.
    @test K.citation(kb, "2609.00001") ==
          "Lovelace, A., & Reef Survey Team. (2026). Reef & lagoon. arXiv preprint arXiv:2609.00001. https://arxiv.org/abs/2609.00001"
    @test K.citation(kb, "doc-0123456789") == rstrip("A handbook. (n.d.). " * K.document_link(kb.config, "doc-0123456789"))
    c = K.cite_json(kb, "2609.00001")
    @test c["reference"] == "@arXiv:2609.00001" && c["cite"] == "[@arXiv:2609.00001]" && c["bibtex"] == bib_entry(kb, "2609.00001"; docpage = false)
    @test K.cite_json(kb, "doc-0123456789")["cite"] == "[@handbook]"
    close(kb)
end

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

@zset "nightly ingest" begin
    (; DateTime, Time, Hour, Day) = K.Dates
    la = K.TimeZones.TimeZone("America/Los_Angeles")
    # 02:00 in Los Angeles is 09:00 UTC in summer and 10:00 in winter; before it, the night before's is the latest.
    @test K.nightly_due(Time(2), la, DateTime(2026, 10, 10, 8, 59)) == DateTime(2026, 10, 9, 9)
    @test K.nightly_due(Time(2), la, DateTime(2026, 10, 10, 9)) == DateTime(2026, 10, 10, 9)
    @test K.nightly_due(Time(2), la, DateTime(2026, 12, 10, 12)) == DateTime(2026, 12, 10, 10)
    # The night the clocks skip 02:00 it comes at 03:00; the night they pass 01:30 twice, at the first.
    @test K.nightly_due(Time(2), la, DateTime(2027, 3, 14, 12)) == DateTime(2027, 3, 14, 10)
    @test K.nightly_due(Time(1, 30), la, DateTime(2026, 11, 1, 12)) == DateTime(2026, 11, 1, 8, 30)
    @test_throws "nightly_ingest" K.validate(temp_config(shared = K.SharedConfig(nightly_ingest = "25:00")))
    @test_throws "timezone" K.validate(temp_config(shared = K.SharedConfig(timezone = "Mars/Olympus")))
    @test occursin("4 summaries written", K.format_ingest([(; id = "code-x", ok = true, parsed = true, summarized = 4,
                                                            embedded = Dict{String,Int}(), error = nothing, seconds = 1.0)]))

    dir = mktempdir()
    write(joinpath(dir, "a.jl"), "f() = 1\n")
    kb = open_kb(temp_config(layers = Layer[]))
    id = K.add_codebase!(kb, dir; name = "nightly")
    K.create_project!(kb, "Nightly"; key = "NI", codebase = id, by = K.person("Rowan"))
    K.add_codebase!(kb, mktempdir(); name = "unlinked")                    # in no project: left alone
    finished(job) = (timedwait(() -> job.finished !== nothing, 60); job)
    night = DateTime(2026, 10, 10, 9, 30)                                    # 02:30 in Los Angeles
    # Never read, and no pass yet: the missed night is caught up at once.
    @test K.changed_codebases(kb) == [id]
    job = finished(K.nightly_ingest!(kb; now = night))
    @test job.name == "nightly ingest: 1 codebase(s)" && job.status == :done && only(job.result).ok && only(job.result).parsed
    @test isempty(K.changed_codebases(kb))
    # Changed later that night: read the next night, not before.
    write(joinpath(dir, "b.jl"), "g() = 2\n")
    @test K.nightly_ingest!(kb; now = night + Hour(3)) === nothing && K.changed_codebases(kb) == [id]
    # A job already working on it keeps it; the night after, it is read.
    busy = K.start_job(j -> while !K.cancelled(j); sleep(0.05); end, "reading"; ids = [id])
    @test K.nightly_ingest!(kb; now = night + Day(1)) === nothing
    finished(K.cancel!(busy))
    @test K.nightly_ingest!(kb; now = night + Day(1) + Hour(1)) === nothing          # that night's pass is spent
    job = finished(K.nightly_ingest!(kb; now = night + Day(2)))
    @test job.status == :done && only(job.result).parsed && isempty(K.changed_codebases(kb))
    # Unchanged, nothing is started.
    @test K.nightly_ingest!(kb; now = night + Day(3)) === nothing
    close(kb)

    # With no time set there is no pass.
    kb = open_kb(temp_config(layers = Layer[], shared = K.SharedConfig(nightly_ingest = "")))
    id = K.add_codebase!(kb, dir; name = "nightly")
    K.create_project!(kb, "Nightly"; key = "NI", codebase = id, by = K.person("Rowan"))
    @test K.nightly_ingest!(kb; now = night) === nothing && K.changed_codebases(kb) == [id]
    @test ismissing(scalar(kb, "SELECT value FROM kv WHERE key = 'nightly_ingest_at'"))
    close(kb)
end

@zset "the watch takes in what it rates" begin
    kb = open_kb(temp_config(layers = Layer[]))
    rate(id, r, why) = K.execute!(kb, """INSERT INTO watch (doc_id, title, authors, abstract, published, category, score, area, area_score,
                                         nearest, found_at, relevance, reason) VALUES (?, ?, '[]', 'About it.', '2026-10-10', 'physics.ao-ph',
                                         0.5, 'Corals', 0.5, '[]', ?, ?, ?)""", (id, "Paper $id", K.now_iso(), r, why))
    rate("2610.00011", 3, "The group's own question."); rate("2610.00012", 2, "Bears on the reef work.")
    rate("2610.00013", 1, "Tangential."); rate("2610.00014", 0, "Another field.")
    read, recorded = String[], String[]
    took = K.take_watched!(kb; read_in_full = (ids, _) -> append!(read, ids), record = ids -> append!(recorded, ids))
    # Central and related read in full, peripheral recorded, unrelated let go.
    @test took.read == read == ["2610.00011", "2610.00012"] && took.recorded == recorded == ["2610.00013"]
    @test ismissing(K.paper_id(kb, "2610.00014"))
    @test only(K.mentions(kb, "2610.00011")).source == "watch" && only(K.mentions(kb, "2610.00011")).message == "central: The group's own question."
    @test [(t.id, t.taken, t.read) for t in K.watch_taken(kb)][1:3] ==
          [("2610.00011", "read", false), ("2610.00012", "read", false), ("2610.00013", "recorded", false)]
    @test isempty(K.take_watched!(kb; read_in_full = (ids, _) -> error("again"), record = ids -> error("again")).read)   # each once
    # Taken in, they are still the paper of the day's candidates; their pages say how they came.
    @test [c.id for c in K.daily_candidates(kb)][1:2] == ["2610.00011", "2610.00012"]
    K.execute!(kb, "UPDATE papers SET metadata_at = ?, title = 'Paper 2610.00011' WHERE doc_id = '2610.00011'", (K.now_iso(),))
    post = only(K.paper_json(K.site_paper(kb, "2610.00011"; related = false))["posts"])
    @test (post["where"], post["rating"], post["reason"]) == ("Added from the arXiv watch", "central", "The group's own question.")
    @test K.watch_taken_json(kb)[1]["slug"] == K.page_slug("2610.00011")
    # Removed, it leaves the list and is not taken in again.
    K.remove_paper!(kb, "2610.00013")
    @test "2610.00013" ∉ [t.id for t in K.watch_taken(kb)]
    @test K.take_watched!(kb; read_in_full = (ids, _) -> error("again"), record = ids -> error("again")).recorded == String[]
    close(kb)
    # Thresholds above 3 take nothing in.
    kb = open_kb(temp_config(layers = Layer[], watch_read_from = 4, watch_record_from = 4))
    K.execute!(kb, """INSERT INTO watch (doc_id, title, authors, abstract, published, category, score, area, area_score, nearest, found_at, relevance)
                      VALUES ('2610.00021', 'P', '[]', '', '2026-10-10', 'x', 0.5, 'A', 0.5, '[]', ?, 3)""", (K.now_iso(),))
    @test K.take_watched!(kb; read_in_full = (ids, _) -> error("none"), record = ids -> error("none")) == (; read = String[], recorded = String[])
    @test ismissing(K.paper_id(kb, "2610.00021"))
    close(kb)
    # Cancelled, the watch stops between papers, and the next takes in the rest.
    kb = open_kb(temp_config(layers = Layer[]))
    rate("2610.00031", 3, "First."); rate("2610.00032", 3, "Second.")
    read = String[]
    took = K.take_watched!(kb; read_in_full = (ids, _) -> append!(read, ids), record = ids -> nothing, cancelled = () -> !isempty(read))
    @test took.read == read == ["2610.00031"] && ismissing(K.paper_id(kb, "2610.00032"))
    @test K.take_watched!(kb; read_in_full = (ids, _) -> append!(read, ids), record = ids -> nothing).read == ["2610.00032"]
    close(kb)
end

@zset "a recorded paper has the watch's text until arXiv's record comes" begin
    kb = open_kb(temp_config(layers = [Layer(; name = "paper-t", model = "m", unit = :paper)]))
    watched(id) = K.execute!(kb, """INSERT INTO watch (doc_id, title, authors, abstract, published, category, score, area, area_score,
                                    nearest, found_at) VALUES (?, ?, '["Ada Byron"]', 'On tides.', '2026-10-10', 'physics.ao-ph',
                                    0.5, 'Corals', 0.5, '[]', ?)""", (id, "Tides $id", K.now_iso()))
    watched("2610.00041")
    K.add_papers!(kb, ["2610.00041", "2610.00042"]; source = "watch")
    p = K.paper_row(kb, "2610.00041")
    @test (p.title, p.abstract, p.authors, p.published, p.primary_category) ==
          ("Tides 2610.00041", "On tides.", """["Ada Byron"]""", "2026-10-10", "physics.ao-ph") && ismissing(p.metadata_at)
    l = only(K.record_layers(kb.config))
    @test only(K.units(kb, l, "2610.00041")).text == "Tides 2610.00041\n\nOn tides."
    # With no text at all, a paper has nothing to embed: no vector of its id alone.
    @test isempty(K.units(kb, l, "2610.00042"))
    plan = sync_plan(kb)
    @test [t.id for t in plan if t.action == :embed] == ["2610.00041"]
    @test sort([t.id for t in plan if t.action == :metadata]) == ["2610.00041", "2610.00042"]
    # One recorded before its text was kept is filled from the watch, as a sync does first.
    K.execute!(kb, "INSERT INTO papers (doc_id, added_at) VALUES ('2610.00043', ?)", (K.now_iso(),))
    watched("2610.00043")
    @test K.fill_from_watch!(kb) == 1 && K.paper_row(kb, "2610.00043").title == "Tides 2610.00043"
    # arXiv's record, once fetched, is what stays.
    K.execute!(kb, "UPDATE papers SET title = 'Tides, revised', abstract = '', metadata_at = ? WHERE doc_id = '2610.00041'", (K.now_iso(),))
    @test K.fill_from_watch!(kb) == 0 && K.paper_row(kb, "2610.00041").title == "Tides, revised"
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

@zset "base set" begin
    kb = open_kb(temp_config())
    add_papers!(kb, ["2609.00001", "2609.00002"])
    for (id, at, who) in (("2609.00001", 1.7e9, "Ada"), ("2609.00001", 1.7e9 + 100, "Alan"), ("2609.00002", 1.7e9 + 200, "Alan"))
        K.execute!(kb, "INSERT INTO mentions (paper_id, source, channel, posted_at, author) VALUES (?, 'seminar', 'reading-list', ?, ?)",
                   (K.paper_id(kb, id), at, who))
    end
    K.execute!(kb, "UPDATE papers SET title = 'T ' || doc_id, abstract = 'A', authors = '[\"X\"]', categories = '[]', metadata_at = 'x'")
    uri = "https://orcid.org/0000-0002-1694-233X"
    K.execute!(kb, "UPDATE papers SET author_orcids = ? WHERE doc_id = '2609.00001'", (K.stored_orcids(["X"], [uri]),))
    base = joinpath(mktempdir(), "base.json")
    @test export_base_set(kb, base; source = "seminar") == 2
    close(kb)

    # A new knowledge base seeds itself from its base set; an existing one does not.
    fresh = open_kb(temp_config(base_set = base))
    @test K.scalar(fresh, "SELECT count(*) FROM papers") == 2
    @test [m.author for m in mentions(fresh, "2609.00001")] == ["Ada", "Alan"]
    @test K.paper_row(fresh, "2609.00002").title == "T 2609.00002"
    @test K.byline_ids(["X"], K.paper_row(fresh, "2609.00001").author_orcids) == [uri]
    @test seed!(fresh, base) == 0
    close(fresh)
    @test K.scalar(open_kb(temp_config(base_set = "")), "SELECT count(*) FROM papers") == 0
end

@zset "S3 signing" begin
    # AWS's published example (Signature Version 4, "GET Object").
    empty_sha = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    auth = K.sigv4_authorization(; method = "GET", path = "/test.txt", payload_hash = empty_sha,
        headers = Dict("host" => "examplebucket.s3.amazonaws.com", "range" => "bytes=0-9",
                       "x-amz-content-sha256" => empty_sha, "x-amz-date" => "20130524T000000Z"),
        access_key_id = "AKIAIOSFODNN7EXAMPLE", secret_access_key = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
        region = "us-east-1", amzdate = "20130524T000000Z")
    @test auth == "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, " *
                  "SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, " *
                  "Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"
    @test K.uri_encode("docs/a b~.json"; path = true) == "docs/a%20b~.json" && K.uri_encode("a/b") == "a%2Fb"
    # S3 answers in its namespace, a stand-in in none: elements are found by name either way.
    listing = K.s3_xml(K.HTTP.Response(200, """<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
        <Contents><Key>docs/a&amp;b&#123;.json</Key></Contents><IsTruncated>false</IsTruncated></ListBucketResult>"""))
    @test [K.s3_text(c, "Key") for c in K.s3_elements(listing, "Contents")] == ["docs/a&b{.json"] && K.s3_text(listing, "IsTruncated") == "false"
    @test_logs K.s3_elements(listing, "Contents")                            # and quietly, with its namespace
    @test K.s3_xml(K.HTTP.Response(200, "")) === nothing && K.s3_text(listing, "NextContinuationToken") === nothing

    # Objects through a stand-in S3 that keeps them in memory and checks every request's signature,
    # on a port of its own, which the signature must name.
    s3 = standin_s3(Dict("key" => "secret"); page = 2)          # two keys a listing, so paging is tested
    objects = s3.objects
    try
        store = S3Store(s3.endpoint, "bucket", "kb", "auto", "key", "secret")
        @test K.read_object(store, "manifest.json") === nothing && !K.has_object(store, "manifest.json")
        K.write_object!(store, "docs/x.json.gz", Vector{UInt8}("hello"))
        @test haskey(objects, "bucket/kb/docs/x.json.gz") && K.has_object(store, "docs/x.json.gz")
        @test String(K.read_object(store, "docs/x.json.gz")) == "hello"
        # A large object goes up in parts, with how much has been sent told as each part is.
        big = rand(UInt8, 20 * 1024^2)
        sent = Int[]
        K.write_object!(store, "site/big.tar.gz", big; progress = (n, total) -> (push!(sent, n); @assert total == length(big)))
        @test objects["bucket/kb/site/big.tar.gz"] == big && isempty(s3.uploads)
        @test length(sent) == 3 && maximum(sent) == length(big)
        # Listing, a page at a time, and deleting.
        K.write_object!(store, "site/a", UInt8[1]); K.write_object!(store, "site/b", UInt8[2])
        @test sort(K.list_objects(store, "site/")) == ["site/a", "site/b", "site/big.tar.gz"]
        K.delete_object!(store, "site/a")
        @test sort(K.list_objects(store, "site/")) == ["site/b", "site/big.tar.gz"] && !haskey(objects, "bucket/kb/site/a")
        # A key the store does not know, or the right key with the wrong secret, is refused.
        @test_throws "HTTP 403" K.read_object(S3Store(s3.endpoint, "bucket", "kb", "auto", "key", "wrong"), "docs/x.json.gz")
        @test_throws "HTTP 403" K.write_object!(S3Store(s3.endpoint, "bucket", "kb", "auto", "nobody", "secret"), "docs/y", UInt8[1])
        # A dataset published to the bucket and imported from it.
        pub, con = open_kb(temp_config(; layers = Layer[])), open_kb(temp_config(; layers = Layer[], dataset = DatasetConfig(; role = :consume)))
        add_papers!(pub, ["2609.00001"])
        K.execute!(pub, "UPDATE papers SET title = 'Coral recovery' WHERE doc_id = '2609.00001'")
        @test publish!(pub; store).uploaded == 1
        @test pull!(con; store).imported == 1 && K.paper_row(con, "2609.00001").title == "Coral recovery"
        close(pub); close(con)
    finally
        close(s3.server)
    end
    # Kept in a folder, the objects outlast the stand-in.
    kept = mktempdir()
    s3 = standin_s3(Dict("key" => "secret"); dir = kept)
    K.write_object!(S3Store(s3.endpoint, "bucket", "kb", "auto", "key", "secret"), "docs/x", Vector{UInt8}("kept"))
    close(s3.server)
    s3 = standin_s3(Dict("key" => "secret"); dir = kept)
    try
        store = S3Store(s3.endpoint, "bucket", "kb", "auto", "key", "secret")
        @test String(K.read_object(store, "docs/x")) == "kept" && K.list_objects(store, "docs/") == ["docs/x"]
    finally
        close(s3.server)
    end
end

@zset "dataset" begin
    HTTP, JSON = K.HTTP, K.JSON
    qdrant, colls, qport = standin_qdrant()
    saved = qdrant_state()
    K.Qdrant.use!("http://127.0.0.1:$qport")
    try
        layer = Layer(; name = "chunk-t", model = "m", unit = :chunk)
        s = Summarizer(; name = "sum", url = "http://127.0.0.1:1", model = "m")
        pub = open_kb(temp_config(qdrant_url = "http://127.0.0.1:$qport", layers = [layer], summarizers = [s], summarizer = "sum", code_summarizer = "sum", judge = "sum"))
        add_papers!(pub, ["2609.00001", "2609.00002"])
        head(t) = K.Piece(:heading, 1, (0.0, 0.0, 0.0, 0.0), t, 1, 1, "")
        body(t) = K.Piece(:paragraph, 1, (0.0, 0.0, 0.0, 0.0), t, 1, 0, "")
        K.store_parse!(pub, "2609.00001", K.ParsedPaper(1, [head("1. Body"), body("Corals feed on plankton at night.")],
                                                        [K.Section(1, 1, "1", "1. Body", "1. Body", 1, 1)]))
        pid = K.paper_id(pub, "2609.00001")
        K.execute!(pub, "UPDATE papers SET title = 'Corals' WHERE id = ?", (pid,))
        K.execute!(pub, "INSERT INTO mentions (paper_id, source, channel, posted_at, author) VALUES (?, 'seminar', 'reading-list', 1.7e9, 'Ada')", (pid,))
        K.execute!(pub, "INSERT INTO summaries VALUES (?, 'p:2609.00001', 'sum', 'm', 1, 'x', 'About corals.', 1, 1, ?, 'pdf', NULL, NULL)", (pid, K.now_iso()))
        K.execute!(pub, "INSERT INTO classifications VALUES (?, 'sum', 'm', '{\"category\": \"physics.ao-ph\"}', ?)", (pid, K.now_iso()))
        coll = K.ensure_layer!(pub, layer, 3)
        units = K.units(pub, layer, "2609.00001")
        ids = [K.point_id(layer.name, u.key) for u in units]
        K.upsert_vectors!(coll, ids, [Float32[0.5, -0.25, 1.0] for _ in units], [merge(u.payload, Dict("unit" => u.key)) for u in units])
        for (u, id) in zip(units, ids)
            K.execute!(pub, "INSERT INTO embeddings VALUES (?, ?, ?, ?, ?, ?)", (layer.name, u.key, pid, K.text_sha(u.text), id, K.now_iso()))
        end
        K.execute!(pub, "INSERT INTO papers (doc_id, title, added_at, kind) VALUES ('doc-private', 'Mine', ?, 'paper')", (K.now_iso(),))
        cites_corals(ids; _...) = (; found = K.Answers(i => [(arxiv = "2609.00001", doi = nothing, title = "Corals", authors = ["Bea Bard"], year = 2026)]
                                                       for i in ids), error = "")
        @test K.fetch_references!(pub, ["2609.00002"]; s2 = cites_corals).found == 1

        store = DirStore(mktempdir())
        r = publish!(pub; store)
        @test r.documents == 2 && r.changed == 2 && r.uploaded == 2     # the unshared upload stays home
        again = publish!(pub; store)
        @test again.changed == 0 && again.uploaded == 0                 # nothing changed: nothing exported or uploaded
        K.execute!(pub, "DELETE FROM published_docs")
        lost = publish!(pub; store)
        @test lost.changed == 2 && lost.uploaded == 0                   # exported again, but the store has them
        # A vector Qdrant lost: the document's earlier copy stays published, and its record is forgotten
        # for a sync to embed it again; once it is, the document is published whole.
        stream_doc() = K.JSON.parsefile(joinpath(store.dir, "streams", K.stream_name(pub.config) * ".json"))["documents"]["2609.00001"]
        before, gone = stream_doc(), first(ids)
        point = pop!(colls[coll], string(gone))
        K.execute!(pub, "DELETE FROM published_docs")
        @test publish!(pub; store).incomplete == 1 && stream_doc() == before
        @test K.scalar(pub, "SELECT count(*) FROM embeddings WHERE point_id = ?", (gone,)) == 0
        colls[coll][string(gone)] = point
        K.execute!(pub, "INSERT INTO embeddings VALUES (?, ?, ?, ?, ?, ?)", (layer.name, first(units).key, pid, K.text_sha(first(units).text), gone, K.now_iso()))
        @test publish!(pub; store).incomplete == 0 && stream_doc()["hash"] == before["hash"]

        con = open_kb(temp_config(qdrant_url = "http://127.0.0.1:$qport", layers = Layer[], dataset = DatasetConfig(; role = :consume)))
        @test K.Qdrant.search("zemi_test_not_made", [0.1, 0.2]) == []        # nothing embedded in that layer yet
        # The consumer's Qdrant is the same stand-in, so its collection must not be the publisher's.
        empty!(colls)
        @test new_publish(con; store) !== nothing                       # a publish not yet imported
        p = pull!(con; store)
        @test new_publish(con; store) === nothing && !ismissing(K.scalar(con, "SELECT value FROM kv WHERE key = 'dataset_checked'"))
        @test p.documents == 2 && p.imported == 2 && p.removed == 0
        @test K.paper_row(con, "2609.00001").title == "Corals"
        ms = mentions(con, "2609.00001")                                # its arrival and its post in a channel travel with it
        @test [m.source for m in ms] == ["seminar", "added"] && first(ms).author == "Ada"
        @test occursin("plankton", K.read_paper(con, "2609.00001"))
        @test only(x.text for x in summaries(con, "2609.00001")) == "About corals."
        @test K.site_paper(con, "2609.00001"; related = false).provenance.read_mode == "pdf"
        @test classification(con, "2609.00001")["category"] == "physics.ao-ph"
        @test [r.cites for r in K.paper_references(con, "2609.00002")] == ["2609.00001"]   # its fetched reference list goes with it
        @test any(startswith("c:2609.00001:"), K.keyword_ranking(con, "corals"))          # the keyword index is rebuilt
        got = K.fetch_vectors(K.collection_name(con.config, layer), ids)
        unit(v) = v ./ sqrt(sum(abs2, v))                  # cosine collections keep vectors at unit length
        @test length(got) == length(ids) && all(v -> isapprox(unit(first(v)), unit(Float32[0.5, -0.25, 1.0]); atol = 1e-3), values(got))
        # The consumer's config follows the dataset's layers and summarizer.
        followed = K.follow_profile(con.config)
        @test [l.name for l in followed.layers] == ["chunk-t"] && followed.summarizer == "sum"
        @test pull!(con; store).imported == 0

        # Changes, sharing and removal reach the consumer, and nothing else is downloaded.
        K.execute!(pub, "UPDATE papers SET title = 'Corals, revised' WHERE doc_id = '2609.00002'")
        K.execute!(pub, "UPDATE papers SET shared = 1 WHERE doc_id = 'doc-private'")
        changes = publish!(pub; store)
        @test changes.changed == 2 && changes.uploaded == 2
        @test pull!(con; store).imported == 2 && K.paper_row(con, "2609.00002").title == "Corals, revised"
        K.remove_paper!(pub, "2609.00002")
        publish!(pub; store)
        @test pull!(con; store).removed == 1 && ismissing(K.paper_id(con, "2609.00002"))

        # Without Qdrant, a consumer imports everything but the vectors, and a later import adds them.
        late = open_kb(temp_config(qdrant_url = "http://127.0.0.1:$qport", layers = Layer[], collection_prefix = "zemi_late", dataset = DatasetConfig(; role = :consume)))
        K.Qdrant.use!("http://127.0.0.1:1")
        @test pull!(late; store).imported == 2
        @test occursin("plankton", K.read_paper(late, "2609.00001")) && isempty(K.query(late, "SELECT * FROM embeddings"))
        unembedded() = [d.id for d in K.list_documents(late; state = "unembedded").documents]
        @test "2609.00001" in unembedded() && "2609.00001" in [d.id for d in K.list_documents(late; state = "read").documents]
        @test pull!(late; store).imported == 0                           # nothing to add while Qdrant is away
        K.Qdrant.use!("http://127.0.0.1:$qport")
        @test pull!(late; store).imported == 1                           # the paper with vectors, once Qdrant runs

        # The papers of the day go with the dataset: their analyses, and their figures uploaded once.
        figdir = mkpath(K.figures_dir(pub.config, "2609.00001"))
        image(path, color) = (K.save_image(path, fill(color, 24, 32)); read(path))
        fig1 = image(joinpath(figdir, "fig-1.webp"), K.RGB(0.1, 0.4, 0.8))
        fig2 = image(joinpath(figdir, "fig-2.webp"), K.RGB(0.8, 0.3, 0.1))
        for (n, file) in ((1, "fig-1.webp"), (2, "fig-2.webp"))
            K.execute!(pub, "INSERT INTO figures VALUES (?, ?, ?, ?, ?, ?)", (K.paper_id(pub, "2609.00001"), "figure", n, "Figure $n", "Figure $n. A caption.", file))
        end
        K.execute!(pub, """INSERT INTO daily (day, doc_id, source, why, status, analysis, figures, computable, picked_at, done_at, notebook, notebook_status)
                           VALUES ('2026-10-02', '2609.00001', 'new', 'Why.', 'done', '## What it does', ?, '{"tractable": true}', ?, ?, 'notebooks/daily/x.jl', 'done')""",
                   (K.JSON.json([Dict("label" => "Figure 1", "why" => "It.", "file" => "fig-1.webp"), Dict("label" => "Figure 9", "why" => "Not cut.")]),
                    K.now_iso(), K.now_iso()))
        K.execute!(pub, "INSERT INTO daily (day, doc_id, source, why, status, picked_at) VALUES ('2026-10-03', '2609.00002', 'new', '', 'failed', ?)", (K.now_iso(),))
        publish!(pub; store)
        sha = bytes2hex(K.sha256(fig1))
        @test isfile(joinpath(store.dir, "daily", "figures", "$sha.webp"))
        pull!(con; store)
        d = only(dailies(con))                                           # finished days only
        @test d.day == "2026-10-02" && d.analysis == "## What it does"
        @test read(joinpath(K.figures_dir(con.config, "2609.00001"), "fig-1.webp")) == fig1
        @test [g["file"] for g in d.gallery] == ["fig-1.webp", "fig-2.webp"]         # every figure of the paper, with it
        @test read(joinpath(K.figures_dir(con.config, "2609.00001"), "fig-2.webp")) == fig2
        @test [f["label"] for f in d.figures] == ["Figure 1", "Figure 9"] && !haskey(d.figures[2], "file")
        rm(joinpath(store.dir, "daily", "figures", "$sha.webp"))
        publish!(pub; store)                                             # unchanged: nothing uploaded again
        @test !isfile(joinpath(store.dir, "daily", "figures", "$sha.webp"))
        write(joinpath(store.dir, "daily", "figures", "$sha.webp"), fig1)   # for the members below
        @test !isempty(K.query(late, "SELECT * FROM embeddings WHERE paper_id = ?", (K.paper_id(late, "2609.00001"),)))
        @test !("2609.00001" in unembedded())

        # Every document's figures go with it, each image uploaded once: a member without its PDF shows them.
        # These were cut as PNG images, as before figures were WebP, and are published as they are.
        mine = K.paper_id(pub, "doc-private")
        figdir = mkpath(K.figures_dir(pub.config, "doc-private"))
        old_fig = image(joinpath(figdir, "fig-1.png"), K.RGB(0.2, 0.6, 0.3))
        image(joinpath(figdir, "tab-1.png"), K.RGB(0.9, 0.9, 0.9))
        K.execute!(pub, "INSERT INTO figures VALUES (?, 'figure', 1, 'Figure 1', 'Figure 1. Reef cover.', 'fig-1.png')", (mine,))
        K.execute!(pub, "INSERT INTO figures VALUES (?, 'table', 1, 'Table 1', 'Table 1. Sites.', 'tab-1.png')", (mine,))
        K.execute!(pub, "INSERT INTO figure_cuts VALUES (?, 'pdf-sha', ?)", (mine, K.now_iso()))
        @test publish!(pub; store).changed == 1                          # cutting its figures here republishes it
        @test isfile(joinpath(store.dir, "figures", bytes2hex(K.sha256(old_fig)) * ".png"))
        fresh = open_kb(temp_config(qdrant_url = "http://127.0.0.1:$qport", layers = Layer[], collection_prefix = "zemi_fresh",
                                    dataset = DatasetConfig(; role = :consume, stream = "bea")))
        pull!(fresh; store)
        # Imported as PNG images, and converted to WebP.
        freshdir = K.figures_dir(fresh.config, "doc-private")
        @test [(f.label, f.file) for f in K.paper_figures(fresh, "doc-private")] == [("Figure 1", "fig-1.webp"), ("Table 1", "tab-1.webp")]
        @test sort(readdir(freshdir)) == ["fig-1.webp", "tab-1.webp"] && K.image_size(joinpath(freshdir, "tab-1.webp")) == (32, 24)
        # Imported, they leave the document its stream's: the member does not publish it as its own.
        @test isempty(K.own_documents(fresh, ["doc-private"]))
        # The publisher's own converted: the document's data names them anew, so it is published again,
        # its images as WebP objects; members take them as they come.
        @test K.webp_figures!(pub) == 2 && [f.file for f in K.paper_figures(pub, "doc-private")] == ["fig-1.webp", "tab-1.webp"]
        @test publish!(pub; store).changed == 1
        new_fig = read(joinpath(figdir, "fig-1.webp"))
        @test isfile(joinpath(store.dir, "figures", bytes2hex(K.sha256(new_fig)) * ".webp"))
        @test pull!(fresh; store).imported == 1 && read(joinpath(freshdir, "fig-1.webp")) == new_fig
        @test isempty(K.own_documents(fresh, ["doc-private"]))
        close(pub); close(con); close(late); close(fresh)
    finally
        restore_qdrant!(saved)
        close(qdrant)
    end
end

@zset "exporting documents, their links and a project's findings for tools outside Zemi" begin
    qdrant, colls, qport = standin_qdrant()
    saved = qdrant_state()
    K.Qdrant.use!("http://127.0.0.1:$qport")
    try
        layer = Layer(; name = "chunk-t", model = "m", unit = :chunk)
        kb = open_kb(temp_config(qdrant_url = "http://127.0.0.1:$qport", layers = [layer]))
        add_papers!(kb, ["2609.00001", "2609.00002"])
        head(t) = K.Piece(:heading, 1, (0.0, 0.0, 0.0, 0.0), t, 1, 1, "")
        body(t) = K.Piece(:paragraph, 1, (0.0, 0.0, 0.0, 0.0), t, 1, 0, "")
        K.store_parse!(kb, "2609.00001", K.ParsedPaper(1, [head("1. Body"), body("Corals feed on plankton at night.")],
                                                       [K.Section(1, 1, "1", "1. Body", "1. Body", 1, 1)]))
        p1, p2 = K.paper_id(kb, "2609.00001"), K.paper_id(kb, "2609.00002")
        coll = K.ensure_layer!(kb, layer, 3)
        units = K.units(kb, layer, "2609.00001")
        ids = [K.point_id(layer.name, u.key) for u in units]
        K.upsert_vectors!(coll, ids, [Float32[0.5, -0.25, 1.0] for _ in units], [merge(u.payload, Dict("unit" => u.key)) for u in units])
        for (u, id) in zip(units, ids)
            K.execute!(kb, "INSERT INTO embeddings VALUES (?, ?, ?, ?, ?, ?)", (layer.name, u.key, p1, K.text_sha(u.text), id, K.now_iso()))
        end
        K.execute!(kb, "INSERT INTO document_links (from_id, to_id, kind) VALUES (?, ?, 'cites')", (p2, p1))
        K.execute!(kb, "INSERT INTO papers (doc_id, title, added_at, kind) VALUES ('doc-private', 'Mine', ?, 'paper')", (K.now_iso(),))
        ada = K.person("Ada")
        K.create_project!(kb, "Reefs"; key = "RF", by = ada)
        ref = K.create_finding!(kb, "RF", "Corals feed at night."; body = "From the field notes.",
                                evidence = [(; kind = "paper", target = "2609.00001", excerpt = "Corals feed on plankton at night.", page = 1)], by = ada)

        dir = mktempdir()
        r = K.export_folder!(kb, dir; findings = ["rf"])
        @test r == (; documents = 2, incomplete = String[], links = 1, findings = 1)     # the unshared upload stays home
        m = K.JSON.parsefile(joinpath(dir, "streams", "export.json"))
        @test sort(collect(keys(m["documents"]))) == ["2609.00001", "2609.00002"] && m["dims"] == Dict("chunk-t" => 3)
        @test isfile(joinpath(dir, "profile.json"))
        object(dir_, hash) = K.JSON.parse(String(K.gunzip(read(joinpath(dir, dir_, hash * ".json.gz")))))
        doc = object("docs", m["documents"]["2609.00001"]["hash"])
        @test doc["chunks"][1]["text"] == "Corals feed on plankton at night." && length(doc["embeddings"]) == length(units)
        @test isfile(joinpath(dir, "docs", m["documents"]["2609.00001"]["hash"] * ".vec.gz"))
        @test object("links", m["links"]) == [Dict("from" => "2609.00002", "to" => "2609.00001", "kind" => "cites")]
        f = only(object("findings", m["findings"]))
        @test f["ref"] == ref && f["claim"] == "Corals feed at night." && f["status"] == "draft"
        @test only(f["evidence"])["target"] == "2609.00001" && only(f["evidence"])["relation"] == "supports" && only(f["evidence"])["page"] == 1
        # Chosen documents only, and no findings unless asked for.
        one = mktempdir()
        @test K.export_folder!(kb, one; ids = ["2609.00002"]) == (; documents = 1, incomplete = String[], links = 1, findings = 0)
        @test K.JSON.parsefile(joinpath(one, "streams", "export.json"))["findings"] === nothing
        @test_throws ErrorException K.export_folder!(kb, mktempdir(); ids = ["2609.99999"])
        # A vector Qdrant lost: the document is written without it, and the knowledge base keeps its record.
        pop!(colls[coll], string(first(ids)))
        @test K.export_folder!(kb, mktempdir(); ids = ["2609.00001"]).incomplete == ["2609.00001"]
        @test K.scalar(kb, "SELECT count(*) FROM embeddings WHERE point_id = ?", (first(ids),)) == 1
        close(kb)
    finally
        restore_qdrant!(saved)
        close(qdrant)
    end
end

@zset "streams: several members publishing to one dataset" begin
    s = Summarizer(; name = "sum", url = "http://127.0.0.1:1", model = "m")
    member(role, stream = ""; summarizer = "sum") = open_kb(temp_config(; layers = Layer[], summarizers = [s, Summarizer(; name = "other", url = "http://127.0.0.1:1", model = "o")],
        summarizer, code_summarizer = summarizer, judge = summarizer, dataset = DatasetConfig(; role, stream)))
    head(t) = K.Piece(:heading, 1, (0.0, 0.0, 0.0, 0.0), t, 1, 1, "")
    body(t) = K.Piece(:paragraph, 1, (0.0, 0.0, 0.0, 0.0), t, 1, 0, "")
    function read!(kb, id, text)
        add_papers!(kb, [id])
        K.store_parse!(kb, id, K.ParsedPaper(1, [head("1. Body"), body(text)], [K.Section(1, 1, "1", "1. Body", "1. Body", 1, 1)]))
        K.execute!(kb, "UPDATE papers SET title = ? WHERE doc_id = ?", (text, id))
    end
    summarize!(kb, id, text) = K.execute!(kb, "INSERT OR REPLACE INTO summaries VALUES (?, ?, 'sum', 'm', 1, 'x', ?, 1, 1, ?, NULL, NULL, NULL)",
                                          (K.paper_id(kb, id), "p:$id", text, K.now_iso()))
    streams_of(kb) = Dict(r.doc_id => r.stream for r in K.query(kb, "SELECT doc_id, stream FROM dataset_docs"))
    store = DirStore(mktempdir())
    ada, bea, con = member(:publish, "ada"), member(:publish, "bea"), member(:consume)
    @test_throws "nothing has been published" pull!(con; store)
    @test pull!(ada; store).imported == 0                             # the first publisher has nothing to import
    read!(ada, "2609.00001", "Reef recovery after bleaching.")
    read!(bea, "2609.00002", "Larval settlement on reefs.")
    @test publish!(ada; store).documents == 1 && isfile(joinpath(store.dir, "profile.json"))
    @test publish!(bea; store).documents == 1
    @test isfile(joinpath(store.dir, "streams", "ada.json")) && isfile(joinpath(store.dir, "streams", "bea.json"))
    # Each member imports the other's stream, and publishes only what it read itself.
    @test new_publish(ada; store) !== nothing
    a = pull!(ada; store)
    @test (a.streams, a.documents, a.imported) == (2, 2, 1) && streams_of(ada) == Dict("2609.00002" => "bea")
    @test new_publish(ada; store) === nothing                          # its own stream is not news to it
    @test publish!(ada; store).documents == 1
    pull!(bea; store)
    c = pull!(con; store)
    @test c.imported == 2 && streams_of(con) == Dict("2609.00001" => "ada", "2609.00002" => "bea")
    @test K.paper_row(con, "2609.00002").title == "Larval settlement on reefs."
    # A member who reads another's document again publishes it: the more complete copy is imported.
    summarize!(ada, "2609.00002", "Settlement, summarized.")
    @test K.own_documents(ada, ["2609.00001", "2609.00002"]) == ["2609.00001", "2609.00002"]
    @test publish!(ada; store).documents == 2
    @test pull!(con; store).imported == 1 && streams_of(con)["2609.00002"] == "ada"
    @test only(x.text for x in summaries(con, "2609.00002")) == "Settlement, summarized."
    @test pull!(bea; store).imported == 1 && streams_of(bea)["2609.00002"] == "ada"
    publish!(bea; store)
    # Bea's copy is now Ada's, as imported, so Bea's stream no longer carries it.
    @test isempty(K.JSON.parsefile(joinpath(store.dir, "streams", "bea.json"))["documents"])
    # What its stream drops goes from those who imported it.
    K.remove_paper!(ada, "2609.00001")
    publish!(ada; store)
    @test pull!(con; store).removed == 1 && ismissing(K.paper_id(con, "2609.00001"))
    @test pull!(bea; store).removed == 1
    # The first publish set the dataset's models; a member making documents another way is refused.
    cy = member(:publish, "cy"; summarizer = "other")
    read!(cy, "2609.00003", "Coral spawning.")
    @test_throws "does not make documents the way the dataset does" publish!(cy; store)
    @test !isfile(joinpath(store.dir, "streams", "cy.json"))
    @test K.profile_differences(K.read_profile(store), cy.config) == ["the summarizer is other here and sum in the dataset",
                                                                    "the code summarizer is other here and sum in the dataset"]
    @test K.follow_profile(K.with_config(cy.config; data_dir = con.config.data_dir)).summarizer == "sum"   # as an import leaves it
    # Following it keeps where this machine reaches a layer's model, and the layers searched.
    here = K.with_config(cy.config; data_dir = mktempdir(), layers = [Layer(; name = "l", model = "m", unit = :chunk, url = "http://127.0.0.1:9", key = "env:K")],
                         search_layers = ["l"])
    write(K.profile_cache(here), K.JSON.json(Dict("layers" => [K.layer_json(Layer(; name = "l", model = "m", unit = :chunk))],
                                                  "summarizers" => [], "summarizer" => "sum", "code_summarizer" => "sum")))
    followed = K.follow_profile(here)
    @test (only(followed.layers).url, only(followed.layers).key, followed.search_layers) == ("http://127.0.0.1:9", "env:K", ["l"])
    @test_throws "must be lowercase" K.stream_name(K.with_config(cy.config; dataset = DatasetConfig(; role = :publish, stream = "Ada Lovelace")))
    # A paper of the day naming a file outside its paper's figures is not taken in.
    goodday = Dict("day" => "2026-10-02", "doc_id" => "2609.00002", "figures" => [Dict("file" => "fig-1.png")], "gallery" => [])
    @test K.imported_day_ok(goodday)
    @test !K.imported_day_ok(merge(goodday, Dict("figures" => [Dict("file" => "../../../.bashrc")])))
    @test !K.imported_day_ok(merge(goodday, Dict("doc_id" => "../escape"))) && !K.imported_day_ok(merge(goodday, Dict("day" => "../x")))
    # Figures are named as WebP images, or PNG ones as published before; nothing else is taken in.
    @test K.imported_day_ok(merge(goodday, Dict("figures" => [Dict("file" => "fig-1.webp")], "gallery" => [Dict("file" => "table-2.png")])))
    @test !K.imported_day_ok(merge(goodday, Dict("figures" => [Dict("file" => "fig-1.svg")])))
    @test !K.imported_day_ok(merge(goodday, Dict("gallery" => [Dict("file" => "fig-1.html")])))
    sha = repeat("a", 64)
    @test K.figure_ok(Dict("file" => "fig-1.webp", "sha" => sha)) && K.figure_ok(Dict("file" => "table-2.png", "sha" => sha))
    @test !any(f -> K.figure_ok(Dict("file" => f, "sha" => sha)), ["fig-1.svg", "fig-1.jpg", "fig-1.webp.sh", ".webp", "../fig-1.webp", "fig-1.WEBP"])
    @test K.figure_key("figures", sha, "fig-1.webp") == "figures/$sha.webp" && K.figure_key("daily/figures", sha, "fig-1.png") == "daily/figures/$sha.png"
    # Copies compared: the most complete, then the newest, then the stream named last.
    entry(complete, at) = Dict("documents" => Dict("x" => Dict{String,Any}("hash" => "h", "complete" => complete, "at" => at)))
    pick(streams) = first(K.stream_winners(streams)["x"])
    @test pick(Dict("ada" => entry([1, 1, 0], "2026-10-01"), "bea" => entry([1, 0, 1], "2026-10-05"))) == "ada"
    @test pick(Dict("ada" => entry([1, 0, 9], "2026-10-01"), "bea" => entry([1, 0, 1], "2026-10-05"))) == "bea"   # not by how many
    later = Dict("ada" => entry([1, 0, 9], "2026-10-09"), "bea" => entry([1, 0, 1], "2026-10-01"))
    later["bea"]["documents"]["x"]["version"] = "v2"; later["ada"]["documents"]["x"]["version"] = "v1"
    @test pick(later) == "bea"                                                                      # the latest version first
    @test pick(Dict("ada" => entry([1, 0, 1], "2026-10-01"), "bea" => entry([1, 0, 1], "2026-10-05"))) == "bea"
    @test pick(Dict("bea" => entry([1, 0, 1], "2026-10-01"), "ada" => entry([1, 0, 1], "2026-10-01"))) == "bea"
    # The papers of the day from every stream; a day two members picked, as it was finished last.
    day(kb, id, done) = K.execute!(kb, """INSERT OR REPLACE INTO daily (day, doc_id, source, why, status, analysis, figures, computable, picked_at, done_at)
                                          VALUES ('2026-10-02', ?, 'new', 'Why.', 'done', ?, '[]', '{}', ?, ?)""", (id, "About $id, by $(kb.config.dataset.stream).", done, done))
    day(ada, "2609.00002", "2026-10-02T08:00:00Z")
    day(bea, "2609.00002", "2026-10-02T09:00:00Z")
    publish!(ada; store); publish!(bea; store)
    pull!(con; store)
    @test only(dailies(con)).analysis == "About 2609.00002, by bea."
    # The models the dataset's profile names are not set here, but shown as the dataset's.
    @test_throws "follow the dataset's profile" K.save_settings!(con, Dict("summarizer" => "x"))
    @test only(s for s in K.settings_json(con)["settings"] if s["key"] == "summarizer")["follows"]
    pull!(ada; store)
    @test only(dailies(ada)).analysis == "About 2609.00002, by bea."
    # Two papers for one day: the one finished last, for every member, though the other was picked later.
    other_day(kb, id, picked, done) = K.execute!(kb, """INSERT INTO daily (day, doc_id, source, why, status, analysis, figures, computable, picked_at, done_at)
                                                       VALUES ('2026-10-04', ?, 'new', 'Why.', 'done', 'About it.', '[]', '{}', ?, ?)""", (id, picked, done))
    other_day(ada, "2609.00001", "2026-10-04T08:00:00Z", "2026-10-04T12:00:00Z")
    other_day(bea, "2609.00002", "2026-10-04T09:00:00Z", "2026-10-04T10:00:00Z")
    publish!(ada; store); publish!(bea; store)
    foreach(kb -> pull!(kb; store), (ada, bea, con))
    @test all(kb -> first(dailies(kb)).id == "2609.00001", (ada, bea, con))
    foreach(close, (ada, bea, con, cy))
end

@zset "content through the streams" begin
    member(role, stream = "") = open_kb(temp_config(; layers = Layer[], dataset = DatasetConfig(; role, stream)))
    page(kb) = (f = K.content_path(kb.config, "pages", "about.md"); isfile(f) ? read(f, String) : nothing)
    write_page(kb, text) = (mkpath(K.content_path(kb.config, "pages")); write(K.content_path(kb.config, "pages", "about.md"), text))
    store = DirStore(mktempdir())
    ada, bea, con = member(:publish, "ada"), member(:publish, "bea"), member(:consume)
    write_page(ada, "Written by Ada.")
    write(joinpath(mkpath(K.content_path(ada.config, "notebooks")), "Manifest.toml"), "each machine's own")
    # A project's own files are its members' alone: the streams do not carry them.
    write(joinpath(mkpath(K.project_notebooks_dir(ada.config, "RF")), "survey.jl"), "members only")
    add_papers!(ada, ["2609.00001"])
    publish!(ada; store)
    @test only(keys(K.JSON.parsefile(joinpath(store.dir, "streams", "ada.json"))["content"])) == "pages/about.md"
    pull!(bea; store)
    @test page(bea) == "Written by Ada."
    # A change made to the file as it is elsewhere is taken there; the one who took it no longer carries it.
    write_page(bea, "Edited by Bea.")
    publish!(bea; store)
    pull!(ada; store); pull!(con; store)
    @test page(ada) == "Edited by Bea." && page(con) == "Edited by Bea."
    publish!(ada; store)
    @test isempty(K.JSON.parsefile(joinpath(store.dir, "streams", "ada.json"))["content"])
    # Both change it: each keeps their own, with the other's set aside; others take the newest.
    write_page(ada, "Ada's version."); write_page(bea, "Bea's version.")
    publish!(ada; store); publish!(bea; store)
    pull!(ada; store)
    @test page(ada) == "Ada's version." && only(K.content_conflicts(ada)).stream == "bea"
    pull!(con; store)
    @test page(con) == "Bea's version."                               # (published in the same second: the stream named last)
    # Settled as Ada's: published as a change to Bea's, which Bea and everyone else then take.
    @test startswith(K.resolve_conflict!(ada, "pages/about.md"; take = false), "pages/about.md stands")
    @test isempty(K.content_conflicts(ada))
    publish!(ada; store)
    pull!(bea; store); pull!(con; store)
    @test page(bea) == "Ada's version." && page(con) == "Ada's version." && isempty(K.content_conflicts(bea))
    # Settled as the other's: the file here becomes it.
    write_page(ada, "Ada again."); write_page(bea, "Bea again.")
    publish!(bea; store)
    pull!(ada; store)
    @test_throws "with cy's version" K.resolve_conflict!(ada, "pages/about.md"; take = true, stream = "cy", hash = "none")
    c = only(K.content_conflicts(ada))
    K.resolve_conflict!(ada, "pages/about.md"; take = true, c.stream, c.hash)
    @test page(ada) == "Bea again." && isempty(readdir(K.conflicts_dir(ada.config)))
    # A deletion travels like a change.
    rm(K.content_path(bea.config, "pages", "about.md"))
    publish!(bea; store)
    pull!(ada; store); pull!(con; store)
    @test page(ada) === nothing && page(con) === nothing
    # A file in a stream where a folder is here is not put in the folder's place.
    write(K.content_path(bea.config, "notes"), "Bea's notes, a file.")
    publish!(bea; store)
    mkpath(K.content_path(ada.config, "notes")); write(K.content_path(ada.config, "notes", "kept.md"), "Ada's, in a folder.")
    pull!(ada; store)
    @test isfile(K.content_path(ada.config, "notes", "kept.md"))
    # A stream naming a project's file anyway is not taken.
    m = K.JSON.parsefile(joinpath(store.dir, "streams", "bea.json"))
    m["content"]["projects/RF/notebooks/planted.jl"] = Dict("hash" => "0"^64, "base" => "", "at" => "2026-11-29T00:00:00Z")
    write(joinpath(store.dir, "streams", "bea.json"), K.JSON.json(m))
    pull!(ada; store)
    @test !isfile(joinpath(K.project_notebooks_dir(ada.config, "RF"), "planted.jl"))
    @test K.safe_content_path("pages/a.md") && !K.safe_content_path("../a.md") && !K.safe_content_path("pages/../../a") &&
          !K.safe_content_path("/etc/passwd") && !K.safe_content_path("pages/.hidden")
    # The member on a new machine takes their stream as it is, and publishing it keeps what it carries;
    # publishing before taking it is refused, as it would drop what the stream holds.
    again = member(:publish, "ada")
    @test_throws "import the dataset first" publish!(again; store)
    @test haskey(K.JSON.parsefile(joinpath(store.dir, "streams", "ada.json"))["documents"], "2609.00001")
    pull!(again; store)
    @test !ismissing(K.paper_id(again, "2609.00001"))
    @test publish!(again; store).documents == 1
    @test haskey(K.JSON.parsefile(joinpath(store.dir, "streams", "ada.json"))["documents"], "2609.00001")
    # The first machine, the stream since published from the second, takes it before publishing again.
    @test_throws "import the dataset first" publish!(ada; store)
    pull!(ada; store)
    @test publish!(ada; store).documents == 1
    # An import cancelled part way notes no stream as imported, so the next takes up from there.
    late = member(:consume)
    @test pull!(late; store, cancelled = () -> true).imported == 0 && K.streams_imported(late) == Dict()
    @test pull!(late; store).imported >= 1 && haskey(K.streams_imported(late), "ada")
    foreach(close, (ada, bea, con, again, late))
end

@zset "setting up a new knowledge base" begin
    HTTP, JSON = K.HTTP, K.JSON
    dir = mktempdir()
    cfg = joinpath(dir, "config", "config.toml")
    withenv("ZEMI_CONFIG" => cfg, "XDG_DATA_HOME" => joinpath(dir, "share")) do
        kb = open_kb(K.load_config())
        call(method, target, body = nothing) = (r = K.handle(kb, HTTP.Request(method, target, ["Content-Type" => "application/json"],
                                                                              body === nothing ? UInt8[] : JSON.json(body)), K.local_caller(kb));
                                                (r.status, JSON.parse(String(r.body))))
        empty!(K.SUMMARY_FAILURES)                              # (summaries other testsets failed)
        s, setup = call("GET", "/api/config/setup")
        @test s == 200 && setup["needed"] && any(c -> c["id"] == "q-bio.PE", setup["categories"]) && !isempty(setup["choice"]["models"])
        @test call("GET", "/api/config/setup?needed=1") == (200, Dict("needed" => true, "failing" => nothing))   # the front page's questions alone
        # How it is served, set in Kaimon's panel before anything else, leaves it to be set up.
        K.write_settings!(Dict{String,Any}("service" => Dict{String,Any}("dev" => true)); path = cfg)
        @test K.setup_needed(kb)
        answers = Dict("group" => Dict("name" => "Reef Ecology Lab", "field" => "coral reef ecology", "description" => "Reefs after bleaching.",
                                       "focus_areas" => [Dict("name" => "Recovery", "description" => "How reefs recover"), Dict("name" => " ", "description" => "")]),
                       "watch" => ["q-bio.PE", "nowhere.XX"], "contact" => "lab@example.org", "model" => Dict("id" => "opencode", "model" => "deepseek-v4.1-flash"),
                       "dataset" => Dict("mode" => "start", "store" => "dir:" * joinpath(dir, "dataset"), "stream" => "rowan"))
        @test_throws "A focus area needs a name" K.apply_setup!(kb, answers)
        answers["group"]["focus_areas"] = answers["group"]["focus_areas"][1:1]
        s, err = call("POST", "/api/config/setup", answers)
        @test s == 400 && occursin("nowhere.XX", err["error"]) && K.setup_needed(kb)          # nothing was written
        answers["watch"] = ["q-bio.PE"]
        @test call("POST", "/api/config/setup", answers) == (200, Dict("ok" => true, "job" => nothing))
        c = kb.config
        @test !K.setup_needed(kb) && c.group.name == "Reef Ecology Lab" && only(c.group.focus_areas).name == "Recovery"
        @test c.watch_categories == ["q-bio.PE"] && c.summarizer == c.judge == c.code_summarizer == "deepseek-v4.1-flash"
        @test (c.dataset.role, c.dataset.stream, c.dataset.store) == (:publish, "rowan", "dir:" * joinpath(dir, "dataset"))
        @test occursin("coral reef ecology", first(c.layers).query_prefix)     # nothing embedded yet: the layers follow the field
        @test K.load_config().group.name == "Reef Ecology Lab"                  # in the settings file
        # Run again: the models stay as they are unless chosen anew, a new field keeps the layers the
        # vectors were made with, and choosing to read alone leaves the dataset.
        K.save_settings!(kb, Dict("judge" => "opus-agent-pdf"))
        K.execute!(kb, "INSERT INTO papers (doc_id, title, added_at, kind) VALUES ('2609.00009', 'x', '2026-10-01', 'paper')")
        layer = first(kb.config.layers)
        K.execute!(kb, "INSERT INTO layers VALUES (?, ?, 'paper', 4, 'c', '2026-10-01')", (layer.name, layer.model))
        K.execute!(kb, "INSERT INTO embeddings VALUES (?, 'p:2609.00009', ?, 'x', 1, '2026-10-01')",
                   (layer.name, K.paper_id(kb, "2609.00009")))
        prefix = first(kb.config.layers).query_prefix
        again = merge(answers, Dict("group" => merge(answers["group"], Dict("field" => "marine biology")), "dataset" => Dict("mode" => "alone")))
        delete!(again, "model")
        K.apply_setup!(kb, again)
        @test kb.config.judge == "opus-agent-pdf" && kb.config.summarizer == "deepseek-v4.1-flash"
        @test first(kb.config.layers).query_prefix == prefix && kb.config.group.field == "marine biology"
        @test kb.config.dataset.role == :none
        @test K.current_choice(kb.config) == Dict("id" => "opencode", "model" => "deepseek-v4.1-flash", "url" => "")
        @test_throws "endpoint, its name" K.apply_setup!(kb, merge(again, Dict("dataset" => Dict("mode" => "start", "store" => "s3"))))
        # The models offered, and those made from the choice: a local one, another API with its key saved privately.
        models = setup["choice"]["models"]
        @test any(m -> m["id"] == "opus-agent-pdf" && m["agent"] && m["cost"] === nothing && m["place"] == "claude", models)
        @test any(m -> m["id"] == "opencode" && m["needs"] == "opencode" && m["place"] == "service", models)
        @test !any(m -> m["id"] == "opus-agent-code", models)                             # chosen with its reader
        @test Set(p["id"] for p in setup["choice"]["places"]) == Set(m["place"] for m in models)
        machine = setup["choice"]["machine"]
        @test machine["memory_gb"] > 0 && length(machine["local_models"]) == length(K.LOCAL_MODELS)
        @test count(m -> m["recommended"], machine["local_models"]) <= 1
        # An OpenCode key typed on the page is saved where every OpenCode summarizer finds it.
        @test K.opencode_source(cfg) == ""
        K.ZEN_MODELS[] = (; at = time(), models = [])                                     # Zen not asked
        typed = K.model_choice(c, Dict("id" => "opencode", "model" => "deepseek-v4-flash", "key" => " oc-1 "); config_dir = dirname(cfg))
        @test typed.summarizer == "deepseek-flash" && isempty(typed.summarizers) && K.opencode_source(cfg) == "saved"   # the one named for it
        other_zen = K.model_choice(c, Dict("id" => "opencode", "model" => "glm-5.3"); config_dir = dirname(cfg))
        @test other_zen.summarizer == "zen-glm-5.3" && only(other_zen.summarizers)["key"] == "opencode"
        # Models are tried on a section as papers' are summarized: the sample, with none here yet.
        @test last(K.try_sections(kb))["key"] == "sample" && occursin("breakpoint", K.try_section(kb, "sample").text)
        @test_throws "No section" K.try_section(kb, "nonsense")
        @test K.resolve_key("opencode", "test") == "oc-1" && filemode(K.opencode_key_file(cfg)) & 0o777 == 0o600
        # Choosing on the Configuration page: the summarizer, judge and code summarizer, and what it adds.
        s, chosen = call("POST", "/api/config/model", Dict("id" => "ollama", "model" => "qwen3:14b"))
        @test s == 200 && chosen["model"] == Dict("id" => "ollama", "model" => "qwen3:14b", "url" => "")
        @test kb.config.summarizer == kb.config.judge == kb.config.code_summarizer == "ollama-qwen3-14b"
        @test K.maybe_summarizer(kb.config, "opus-agent-pdf") !== nothing                     # added to, not replaced
        # Failures said plainly, and a summarizer that keeps failing noticed until it summarizes.
        s14 = K.summarizer(kb.config, "ollama-qwen3-14b")
        @test occursin("expired", K.plain_failure(ErrorException("Summarizer x answered HTTP 401: {\"code\":\"api_key_expired\"}"), s14))
        @test occursin("no model qwen3:14b", K.plain_failure(ErrorException("HTTP 404: model \"qwen3:14b\" not found"), s14))
        @test K.summaries_failing(kb.config) === nothing
        K.note_summary!("ollama-qwen3-14b", ErrorException("HTTP 500: busy"))
        @test K.summaries_failing(kb.config) === nothing                                  # once is not yet failing
        foreach(_ -> K.note_summary!("ollama-qwen3-14b", ErrorException("HTTP 500: busy")), 1:2)
        @test K.summaries_failing(kb.config)["count"] == 3
        @test call("GET", "/api/config/setup?needed=1")[2]["failing"]["summarizer"] == "ollama-qwen3-14b"
        K.note_summary!("ollama-qwen3-14b")
        @test K.summaries_failing(kb.config) === nothing
        K.note_summary!("ollama-qwen3-14b", ErrorException("HTTP 401: unauthorized"))       # a refused key, at once
        @test K.summaries_failing(kb.config) !== nothing
        call("POST", "/api/config/model", Dict("id" => "opencode", "model" => "deepseek-v4.1-flash"))
        @test K.summaries_failing(kb.config) === nothing && kb.config.summarizer == "deepseek-v4.1-flash"
        # Pulling refuses a name that is not one, before asking anyone.
        @test_throws "Not a model's name" K.pull_model!(kb, "qwen3; rm -rf")
        agent = K.model_choice(c, Dict("id" => "opus-agent-pdf"); config_dir = dir)
        @test (agent.summarizer, agent.code) == ("opus-agent-pdf", "opus-agent-code")
        local_ = K.model_choice(c, Dict("id" => "ollama", "model" => "qwen3:32b"); config_dir = dir)
        @test local_.summarizer == "ollama-qwen3-32b" && only(local_.summarizers)["url"] == rstrip(c.ollama_url, '/') * "/v1"
        other = K.model_choice(c, Dict("id" => "custom", "url" => "https://api.example.org/v1", "model" => "Reader-2", "key" => "sk-1");
                               config_dir = joinpath(dir, "keys"))
        keyfile = only(other.summarizers)["key"][6:end]
        @test other.summarizer == "reader-2" && strip(read(keyfile, String)) == "sk-1" && filemode(keyfile) & 0o777 == 0o600
        @test_throws "address and model" K.model_choice(c, Dict("id" => "custom"); config_dir = dir)
        # Another agent Kaimon runs: its own default model or one named, for papers and codebases both,
        # reading as much of a paper as it takes in, found as it is chosen.
        codex = K.model_choice(c, Dict("id" => "codex"); config_dir = dir)
        @test (codex.summarizer, codex.code) == ("codex-agent", "codex-agent") &&
              only(codex.summarizers) == Dict("name" => "codex-agent", "kind" => "agent", "model" => "acp:codex", "reads" => "figures")
        @test K.choice_reading(c, Dict("id" => "codex"))["reading"] == "figures"
        @test K.choice_reading(c, Dict("id" => "ollama", "model" => "qwen3:14b")) == Dict("reading" => "", "says" => "")   # not an agent
        saved_models = K.OPENCODE_MODELS[]
        K.OPENCODE_MODELS[] = provider -> "zen/sees\n{\n  \"capabilities\": {\"input\": {\"image\": true}}\n}\n"
        try
            empty!(K.OPENCODE_INPUTS)
            @test only(K.model_choice(c, Dict("id" => "opencode-agent", "model" => "zen/sees"); config_dir = dir).summarizers)["reads"] == "figures"
            @test only(K.model_choice(c, Dict("id" => "opencode-agent", "model" => "zen/plain"); config_dir = dir).summarizers)["reads"] == "text"
            @test occursin("no images or PDFs", K.choice_reading(c, Dict("id" => "opencode-agent", "model" => "zen/plain"))["says"])
            @test occursin("Name a model", K.choice_reading(c, Dict("id" => "opencode-agent"))["says"])
        finally
            K.OPENCODE_MODELS[] = saved_models
            empty!(K.OPENCODE_INPUTS)
        end
        @test only(K.model_choice(c, Dict("id" => "opencode-agent", "model" => "anthropic/claude-sonnet-5"); config_dir = dir).summarizers)["model"] ==
              "acp:opencode:anthropic/claude-sonnet-5"
        @test_throws "Not a model's name" K.model_choice(c, Dict("id" => "gemini", "model" => "x; rm"); config_dir = dir)
        saved_installed = K.AGENT_INSTALLED[]
        try
            K.AGENT_INSTALLED[] = a -> a.id != "gemini"
            offered = Dict(x["id"] => x for x in call("GET", "/api/config/model")[2]["models"])
            @test offered["codex"]["place"] == "agents" && offered["codex"]["needs"] == "acp" && offered["codex"]["account"] == "your ChatGPT plan"
            machine = call("GET", "/api/config/model")[2]["machine"]["acp"]
            @test machine["codex"]["installed"] && !machine["gemini"]["installed"]
            @test occursin("Gemini is not installed here", K.acp_problem("acp:gemini")) && K.acp_problem("acp:codex") === nothing &&
                  K.acp_problem("opus") === nothing && K.acp_problem("acp:claude") === nothing
            @test occursin("not installed", K.try_model(kb, Dict("id" => "gemini"))["error"]) || !K.AGENTS_AVAILABLE[]()
            call("POST", "/api/config/model", Dict("id" => "codex", "model" => "gpt-5.5"))
            @test kb.config.summarizer == kb.config.code_summarizer == "codex-agent-gpt-5.5"
            @test K.current_choice(kb.config) == Dict("id" => "codex", "model" => "gpt-5.5", "url" => "")
            @test !K.reads_pdf(K.maybe_summarizer(kb.config, "codex-agent-gpt-5.5"))
        finally
            K.AGENT_INSTALLED[] = saved_installed
        end
        call("POST", "/api/config/model", Dict("id" => "opencode", "model" => "deepseek-v4.1-flash"))
        # The group's focus areas and the tutoring profile, from the Configuration page.
        K.save_settings!(kb, Dict("group.questions" => [Dict("id" => "stage", "text" => "Your stage?", "options" => ["Student", " ", "Staff"])]))
        @test only(kb.config.group.questions).options == ["Student", "Staff"]
        @test_throws "same id" K.save_settings!(kb, Dict("group.questions" => [Dict("id" => "a", "text" => "A?", "options" => ["x"]),
                                                                              Dict("id" => "a", "text" => "B?", "options" => ["y"])]))
        @test_throws "needs options" K.save_settings!(kb, Dict("group.questions" => [Dict("id" => "a", "text" => "A?", "options" => [])]))
        @test K.coerce_setting("watch.days", "7") === 7 && K.coerce_setting("watch.hours", "1.5") === 1.5 && K.coerce_setting("watch.days", 3) === 3
        # The front page's panels: the default four until the group names its own, kept in the order given.
        @test [p.title for p in kb.config.group.panels] == ["Papers", "Tutor", "Findings", "Projects"]
        K.save_settings!(kb, Dict("group.panels" => [Dict("title" => " Field notes ", "text" => "What we saw.", "link" => "/findings"),
                                                     Dict("title" => "Seminar", "text" => "Thursdays at four.")]))
        @test kb.config.group.panels == [K.Panel("Field notes", "What we saw.", "/findings"), K.Panel("Seminar", "Thursdays at four.", "")]
        @test K.load_config().group.panels == kb.config.group.panels                  # in the settings file too
        page = K.front_page(kb.config)
        @test occursin("- title: \"Field notes\"\n    details: \"What we saw.\"\n    link: \"/findings\"", page) &&
              occursin("- title: \"Seminar\"\n    details: \"Thursdays at four.\"\n", page) && !occursin("Tutor", page)
        @test_throws "needs a title" K.coerce_setting("group.panels", [Dict("text" => "No title")])
        K.save_settings!(kb, Dict("group.panels" => []))
        @test !occursin("features:", K.front_page(kb.config))
        @test_throws "a whole number" K.coerce_setting("watch.days", "seven")
        s, conf = call("GET", "/api/config")
        @test only(x for x in conf["settings"] if x["key"] == "group.focus_areas")["value"] == [Dict("name" => "Recovery", "description" => "How reefs recover")]
        @test only(x for x in conf["settings"] if x["key"] == "dataset.role")["value"] == "none"           # as read alone, above
        @test call("GET", "/api/config/conflicts") == (200, Dict("conflicts" => []))
        # A key someone issued, saved for the dataset it reaches.
        key = """name = "b: rowan"\nrole = "consume"\nendpoint = "https://e.example"\nbucket = "b"\nprefix = "kb"\naccess_key_id = "k"\nsecret_access_key = "s"\n"""
        t = K.save_key(key; config_dir = joinpath(dir, "keys"))
        @test t["role"] == "consume" && t["bucket"] == "b" && filemode(t["credentials"]) & 0o777 == 0o600 && !haskey(t, "stream")
        @test_throws "not a key file" K.save_key("role = \"consume\""; config_dir = joinpath(dir, "keys"))
        close(kb)
    end
end

@zset "the knowledge base's look" begin
    HTTP, JSON = K.HTTP, K.JSON
    kb = open_kb(temp_config())
    c = kb.config
    call(method, target, body = UInt8[]) = (r = K.handle(kb, HTTP.Request(method, target, ["Content-Type" => "image/png"], body), K.local_caller(kb));
                                            (r.status, r.body))
    # Zemi's own images until the content has its own.
    @test !any(b -> b["own"], values(JSON.parse(String(call("GET", "/api/config/brand")[2]))))
    @test first.(K.hero_files(c)) == ["hero-light.svg", "hero-dark.svg"] && occursin("dark: /hero-dark.svg", K.hero_image(c))
    # A logo, not square: centred on a transparent square, then made into the logo, the icon and the favicon.
    red = [K.RGBA{K.N0f8}(1, 0, 0, 1) for _ in 1:60, _ in 1:120]
    @test call("POST", "/api/config/brand/logo", K.png_bytes(red))[1] == 200
    logo = K.PNGFiles.load(K.content_path(c, "assets", "logo.png"))
    @test size(logo) == (256, 256) && K.alpha(logo[10, 128]) == 0 && logo[128, 128] == K.RGBA{K.N0f8}(1, 0, 0, 1)
    @test size(K.PNGFiles.load(K.content_path(c, "assets", "icon.png"))) == (64, 64)
    ico = read(K.content_path(c, "assets", "favicon.ico"))
    @test ico[1:6] == UInt8[0, 0, 1, 0, 3, 0] && ico[7] == 16 && ico[23] == 32 && ico[39] == 48
    @test K.site_icon(c, "favicon.ico") == K.content_path(c, "assets", "favicon.ico")
    # The page shown while the service restarts: its own headline, else the package's.
    @test count("Back in a moment", K.down_page(c)) == 2
    tidy = K.Config(; group = K.Group(; restarting = "Tidying <the> shelves"))
    @test count("Tidying &lt;the&gt; shelves", K.down_page(tidy)) == 2 && !occursin("Back in a moment", K.down_page(tidy))
    @test K.hero_files(c) == ["logo.png" => K.content_path(c, "assets", "logo.png")] && occursin("src: /logo.png", K.hero_image(c))
    @test occursin("at least 64 pixels", String(call("POST", "/api/config/brand/logo", K.png_bytes(red[1:20, 1:20]))[2]))
    @test call("POST", "/api/config/brand/logo", Vector{UInt8}("not an image"))[1] == 400
    # The front page's images: an SVG without scripts or links, or a PNG; one stands in for the other.
    svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 10 10\"><circle cx=\"5\" cy=\"5\" r=\"4\"/></svg>"
    @test call("POST", "/api/config/brand/hero-dark", Vector{UInt8}(svg))[1] == 200
    @test K.hero_files(c) == ["hero-dark.svg" => K.content_path(c, "assets", "hero-dark.svg")]
    @test call("POST", "/api/config/brand/hero-light", K.png_bytes(red))[1] == 200
    @test first.(K.hero_files(c)) == ["hero-light.png", "hero-dark.svg"]
    for bad in ("<svg><script>alert(1)</script></svg>", "<svg onload=\"x()\"></svg>", "<svg><image href=\"https://e.example/x.png\"/></svg>",
                "<svg xmlns:s=\"http://www.w3.org/2000/svg\"><s:script>alert(1)</s:script></svg>", "<svg/onload=\"x()\"></svg>",
                "<!DOCTYPE svg [<!ENTITY x \"y\">]><svg></svg>")
        @test call("POST", "/api/config/brand/hero-dark", Vector{UInt8}(bad))[1] == 400
    end
    @test call("GET", "/api/config/brand/hero-dark")[2] == Vector{UInt8}(svg)
    # Zemi's put back.
    @test call("POST", "/api/config/brand/logo?reset=1")[1] == 200 && !isfile(K.content_path(c, "assets", "favicon.ico"))
    call("POST", "/api/config/brand/hero-light?reset=1"); call("POST", "/api/config/brand/hero-dark?reset=1")
    @test first.(K.hero_files(c)) == ["hero-light.svg", "hero-dark.svg"]
    close(kb)
end

@zset "dataset keys" begin
    HTTP, JSON = K.HTTP, K.JSON
    account = "0123456789abcdef0123456789abcdef"
    tokens = Dict{String,Any}()
    port = 18000 + rand(0:999)
    ok(result) = HTTP.Response(200, JSON.json(Dict("success" => true, "errors" => [], "result" => result)))
    # A stand-in for the Cloudflare API's account token endpoints.
    server = HTTP.serve!("127.0.0.1", port) do req
        HTTP.header(req, "Authorization") == "Bearer issuer" || return HTTP.Response(403, JSON.json(Dict("success" => false,
            "errors" => [Dict("message" => "bad token")])))
        path = HTTP.URI(req.target).path
        base = "/accounts/$account/tokens"
        if req.method == "GET" && path == "$base/permission_groups"
            ok([Dict("id" => "r", "name" => "Workers R2 Storage Bucket Item Read"),
                Dict("id" => "w", "name" => "Workers R2 Storage Bucket Item Write"), Dict("id" => "x", "name" => "Other")])
        elseif req.method == "POST" && path == base
            b = JSON.parse(String(Vector{UInt8}(req.body)))
            id = "tok$(length(tokens) + 1)"
            tokens[id] = Dict("id" => id, "name" => b["name"], "status" => "active", "policies" => b["policies"])
            ok(Dict("id" => id, "value" => "value-of-$id"))
        elseif req.method == "GET" && path == base
            # A page of one at a time, as Cloudflare pages longer lists.
            page = parse(Int, get(HTTP.queryparams(HTTP.URI(req.target)), "page", "1"))
            all = sort!(collect(values(tokens)); by = t -> t["id"])
            HTTP.Response(200, JSON.json(Dict("success" => true, "errors" => [], "result" => all[page:min(page, end)],
                                              "result_info" => Dict("page" => page, "total_pages" => max(length(all), 1)))))
        elseif req.method == "DELETE" && startswith(path, base * "/")
            delete!(tokens, last(split(path, '/'))); ok(Dict())
        else
            HTTP.Response(404, JSON.json(Dict("success" => false, "errors" => [])))
        end
    end
    saved = K.CLOUDFLARE_API[]
    K.CLOUDFLARE_API[] = "http://127.0.0.1:$port"
    try
        dir = mktempdir()
        write(joinpath(dir, "cloudflare_admin"), "api_token = \"issuer\"\n")
        c = Config(; dataset = DatasetConfig(; role = :publish, store = "s3", bucket = "kb-bucket",
            endpoint = "https://$account.r2.cloudflarestorage.com", admin_credentials = joinpath(dir, "cloudflare_admin")))
        key = issue_key(c, "alice")
        @test key.access_key_id == "tok1" && key.secret_access_key == bytes2hex(K.sha256("value-of-tok1"))
        policy = only(tokens["tok1"]["policies"])
        @test only(keys(policy["resources"])) == "com.cloudflare.edge.r2.bucket.$(account)_default_kb-bucket"
        @test [g["id"] for g in policy["permission_groups"]] == ["r"]                    # read-only
        @test [g["id"] for g in only(tokens[issue_key(c, "me"; write = true).token_id]["policies"])["permission_groups"]] == ["r", "w"]
        @test_throws ErrorException issue_key(c, "alice")                               # one key each
        @test Set(k.name for k in list_keys(c)) == Set(["kb-bucket: alice", "kb-bucket: me"])
        # A publisher's name makes their stream, one no other key's holder publishes to.
        @test_throws "makes no stream name" issue_key(c, "李明"; write = true)
        @test_throws "which kb-bucket: alice names too" issue_key(c, "Alice"; write = true)
        @test length(tokens) == 2
        saved_key = K.TOML.parse(K.key_file(c, key))
        @test saved_key["access_key_id"] == "tok1" && saved_key["secret_access_key"] == key.secret_access_key
        quoted = K.with_config(c; group = K.Group(; name = "The \"Reef\" Lab"))
        @test K.TOML.parse(K.key_file(quoted, key))["group"] == "The \"Reef\" Lab"
        @test saved_key["role"] == "consume" && saved_key["bucket"] == "kb-bucket"

        # Its holder installs it: the key saved privately beside their config, whatever that file is
        # named, and the dataset set in its settings file, over a Setup that chose to read alone.
        home = mktempdir()
        cfg = joinpath(home, "kb2.toml")
        write(cfg, "data_dir = \"$(joinpath(home, "data"))\"\n")
        write(K.settings_path(cfg), "[dataset]\nrole = \"none\"\n")
        sent = joinpath(home, "alice.toml")
        write(sent, K.key_file(c, key))
        @test occursin("set the dataset", K.install_key(sent; path = cfg))
        @test filemode(joinpath(home, "r2_read")) & 0o777 == 0o600
        installed = K.load_config(cfg).dataset
        @test installed.role == :consume && installed.bucket == "kb-bucket" && installed.credentials == joinpath(home, "r2_read")
        @test !haskey(K.TOML.parsefile(cfg), "dataset")
        @test occursin("left as it is", K.install_key(sent; path = cfg))
        @test_throws ErrorException K.install_key(joinpath(dir, "cloudflare_admin"); path = cfg)   # not a key file
        # A publisher's key names the stream they publish to, which installing it sets.
        writer = joinpath(home, "rowan.toml")
        write(writer, K.key_file(c, key; write = true, who = "Rowan Hale"))
        @test K.TOML.parsefile(writer)["stream"] == "rowan-hale"
        elsewhere = joinpath(mktempdir(), "config.toml")
        K.install_key(writer; path = elsewhere)
        @test K.load_config(elsewhere).dataset.stream == "rowan-hale"
        revoke_key(c, "alice")
        @test [k.name for k in list_keys(c)] == ["kb-bucket: me"]
        @test_throws K.Refusal revoke_key(c, "alice")

        # The command writes the key to a file only its owner can read, and never prints the secret.
        cfg = joinpath(dir, "zemi")
        mkpath(cfg)
        write(joinpath(cfg, "config.toml"), """
            [dataset]
            role = "publish"
            store = "s3"
            bucket = "kb-bucket"
            endpoint = "https://$account.r2.cloudflarestorage.com"
            admin_credentials = "$(joinpath(dir, "cloudflare_admin"))"
            """)
        out = joinpath(dir, "bob.toml")
        printed = withenv("ZEMI_CONFIG" => joinpath(cfg, "config.toml")) do
            mktemp() do path, io
                status = redirect_stdout(() -> K.cli(["token", "create", "bob", "--out", out]), io)
                close(io)
                (status, read(path, String))
            end
        end
        @test first(printed) == 0 && isfile(out) && filemode(out) & 0o777 == 0o600
        @test !occursin(K.TOML.parsefile(out)["secret_access_key"], last(printed))
        @test K.cli(["token", "create", "carol"]) == 1                                  # no --out: refused
    finally
        K.CLOUDFLARE_API[] = saved
        close(server)
    end
end

@zset "mutool's recovered errors" begin
    # mutool exits with an error after recovering from a fault in a PDF, having written every page.
    dir = mktempdir()
    script(name, body) = (path = joinpath(dir, name); write(path, "#!/bin/sh\n" * body); chmod(path, 0o755); path)
    recovers = script("recovers", """
        if [ "\$1" = pages ]; then echo '<MediaBox l="0" b="0" r="612" t="792" />'; exit 1; fi
        echo '{"pages": []}' > "\$8"; echo 'syntax error: cannot find ExtGState resource' >&2; exit 1
        """)
    fails = script("fails", "echo 'cannot open document' >&2; exit 1\n")
    blocks, sizes = K.read_stext("x.pdf", Config(; mutool = recovers))
    @test isempty(blocks) && sizes == [(612.0, 792.0)]
    e = try K.read_stext("x.pdf", Config(; mutool = fails)); nothing catch e; e end
    @test e isa ErrorException && occursin("cannot open document", e.msg) && occursin("exit 1", e.msg)
    # Unset, it is the one Zemi carries; set, the program named.
    @test K.mutool(Config()) == K.MuPDF_jll.mutool_path && isfile(K.mutool(Config()))
    @test K.mutool(Config(; mutool = fails)) == fails
end

@zset "reference lists under any heading" begin
    # A reference list reads as one wherever the reading put it; prose citing its sources does not.
    @test K.reads_as_references("[1] A. J. Hale, M. A. Marsh, Ordered and chaotic motion, Springer (1992). [2] R. da Costa, D. E. Iles, Appl. Math. Model. 40, 123 (2016).")
    @test K.reads_as_references("Okafor, C. C. & Iles, D. 2024 The residual flow in well-mixed lagoons. J. Mar. Res. 90, 905900205. Marsh, B. H. 2015 J. Mar. Res. 81, 515810606.")
    @test K.reads_as_references("Hale, A. & Okafor, C. Coral recovery after bleaching. Nat. Ecol. Evol. 4, 112 (2020). Marsh, B. Larval supply. Proc. Natl. Acad. Sci. 117, 2201 (2019).")
    @test !K.reads_as_references("Artificial reefs, used in the Red Sea (Hale et al. 2001; Marsh et al. 2002) and the Caribbean (Okafor et al. 2019), work by leveraging larval settlement and tidal flows.")
    @test !K.reads_as_references("We show that the reef crest is a barrier to larval transport [12], and that it breaks up when the perturbation grows [13, 14], as was observed in earlier work.")
    @test !K.reads_as_references("Smith et al. 2020")                                       # too short to tell
    # A bibliography after the acknowledgements, with no heading of its own, is kept out of passages.
    piece(kind, text) = K.Piece(kind, 1, (0.0, 0.0, 0.0, 0.0), text, 0, kind == :heading ? 1 : 0, "")
    body = "The reef crest acts as a barrier to larval transport, and it is what we study here in detail."
    bib = "[1] D. del-Monte-Hale, J. M. Marsh, P. J. Okafor, Physica D 91, 1 (1996). [2] G. C. Iles et al., Phys. Rev. E 108, 054201 (2023)."
    p = K.assign_sections([piece(:heading, "1. Introduction"), piece(:paragraph, body), piece(:heading, "Acknowledgments"),
                           piece(:paragraph, "We thank the group for discussions about this work, which was funded by a grant."),
                           piece(:paragraph, bib)], 1)
    @test [x.kind for x in p.pieces if x.kind != :heading] == [:paragraph, :paragraph, :reference]
    @test !any(c -> occursin("del-Monte", c.text), K.chunk_paper(p))
    # A paper with no headings is one section of everything but its title, its passages in it.
    paged(kind, text, page) = K.Piece(kind, page, (0.0, 0.0, 0.0, 0.0), text, 0, 0, "")
    flat = K.assign_sections([paged(:title, "On larval supply", 1), paged(:paragraph, body, 1), paged(:paragraph, body, 3)], 3)
    s = only(flat.sections)
    @test s.title == "Full text" && (s.page_start, s.page_end) == (1, 3)
    @test [x.section for x in flat.pieces] == [0, 1, 1]
    @test all(c -> c.section == 1, K.chunk_paper(flat))
end

@zset "references" begin
    texts(refs) = [r.text for r in refs]
    # Numbered in one block, with a [12] inside an entry left alone.
    refs = split_references(["[1] A. One, J. Phys. 1, 2 (2001), as in [12]. [2] B. Two, Mar. Biol. 57, 066001 (2017). [3] C. Three (2019)."])
    @test [r.label for r in refs] == ["1", "2", "3"] && refs[1].text == "A. One, J. Phys. 1, 2 (2001), as in [12]."
    # Numbered inline after sentences, an entry split across blocks.
    refs = split_references(["1. Hale, J. W. Generalized equations. Phys. Fluids 27, 102504 (2020). 2. Lindt, D. Über die",
                             "Existenz. Z. angew. Math. 21, 196 (1970)."])
    @test length(refs) == 2 && refs[2].text == "Lindt, D. Über die Existenz. Z. angew. Math. 21, 196 (1970)."
    # Author–year, a line per block: an entry starts with an author; a journal's initial is not one.
    refs = split_references(["Alder, D., Lu, R. and Gibb, H.R. (2006). What Is the Role of the",
                             "Tidal Torque? Astrophys. J. Lett., 569, L255, doi:10.1086/",
                             "379530", "Arden, T.D. (2001) A staggered grid code. J. Comp. Phys. 171, 151"])
    @test length(refs) == 2 && refs[1].doi == "10.1086/379530" && endswith(refs[2].text, "J. Comp. Phys. 171, 151")
    # A DOI broken across lines anywhere is joined back; one that ends a sentence is left as it is.
    @test K.reference_doi("Mar. Biol. 61 (2021) 066022, doi:10.1088/1748-9326/\nabf99f") == "10.1088/1748-9326/abf99f"
    @test K.reference_doi("Phys. Fluids 22, 032505 (2015). doi:10.1063/1.\n4920931") == "10.1063/1.4920931"
    @test K.reference_doi("doi:10.1063/5.0015420. Phys. Fluids follows.") == "10.1063/5.0015420"
    @test K.reference_doi("doi:10.1063/5.0015420 (2020)") == "10.1063/5.0015420"
    # The rest of one lost from the text leaves no DOI, rather than half of one.
    @test K.reference_doi("Phys. Fluids 13 (2006) 092309. doi:10.1063/1.") === nothing
    @test K.reference_doi("https://doi.org/10.1063/5. [HM22b] A.E. Hampton") === nothing
    @test K.reference_doi("doi:10.1088/1748-9326/") === nothing
    # Author–year entries run together in one block.
    refs = split_references(["Garner, D. A. & Marsh, A. H. 1991 Existence of tidal fronts. Phys. Fluids B 3, 2822. " *
                             "Iles, Andrew & Okafor, F. 2023 Direct reef mapping. Phys. Fluids 30, 042511. " *
                             "A.H. Marsh. Tidal equilibrium. Phys. Fluids, 24:1999, 1981. arXiv:physics/0403037v1"])
    @test length(refs) == 3 && startswith(refs[2].text, "Iles") && refs[3].arxiv == "physics/0403037"

    # Matching: by arXiv id, DOI, title and journal reference, never to the citing paper itself.
    kb = open_kb(temp_config(; layers = Layer[]))
    for (id, title, doi, journal, authors) in (
            ("2401.00001", "Citing paper", missing, missing, ["Ada Lovelace"]),
            ("2401.00002", "Fast surveys of reefs", missing, missing, ["Bea Bard"]),
            ("2401.00003", "Another short one", "10.1063/5.0015420", missing, ["Cy Chen"]),
            ("2401.00004", "Larval dispersal across fragmented reefs with protected corridors", missing, missing, ["Di Dee"]),
            ("2401.00005", "Untitled in the citation", missing, "Mar. Biol. 57 (2017) 066001", ["Tomi Ames"]))
        K.execute!(kb, """INSERT INTO papers (doc_id, title, doi, journal_ref, authors, added_at, metadata_at, kind)
                          VALUES (?, ?, ?, ?, ?, ?, ?, 'paper')""", (id, title, doi, journal, K.JSON.json(authors), K.now_iso(), K.now_iso()))
    end
    ix = K.ReferenceIndex(kb)
    cites(text) = (r = K.cited_paper(ix, K.reference("1", text); citing = "2401.00001"); r === nothing ? nothing : r)
    @test cites("B. Bard, Fast surveys, arXiv:2401.00002 (2024).") == ("2401.00002", :arxiv)
    @test cites("C. Chen, Phys. Fluids 27, 102504, doi: 10.1063/5.0015420.") == ("2401.00003", :doi)
    @test cites("D. Dee, Larval dispersal across fragmented reefs with protected corridors, J. Mar. Res. (2023).") == ("2401.00004", :title)
    @test cites("T. Ames et al., Mar. Biol. 57, 066001 (2017).") == ("2401.00005", :journal)
    @test cites("T. Ames et al., Mar. Biol. 58, 066001 (2017).") === nothing              # another volume
    @test cites("A. Lovelace, arXiv:2401.00001.") === nothing                             # not itself
    @test cites("Fast surveys of reefs") === nothing                                      # a short title alone does not match
    # An upload titled with its journal's name is not every paper that journal printed.
    K.execute!(kb, """INSERT INTO papers (doc_id, title, authors, added_at, metadata_at, kind)
                      VALUES ('doc-journal', 'Journal of Computational Physics and Numerical Methods', '[]', ?, ?, 'paper')""", (K.now_iso(), K.now_iso()))
    jx = K.ReferenceIndex(kb)
    @test K.cited_paper(jx, K.reference("1", "C. Sorensen et al., Nonlinear waves, Journal of Computational Physics and Numerical Methods, vol. 195, pp. 355–386, 2004.");
                        citing = "2401.00001") === nothing
    @test K.cited_paper(jx, K.reference("2", "A survey, in Journal of Computational Physics and Numerical Methods 12 (2004) 1."); citing = "2401.00001") === nothing
    @test K.cited_paper(jx, K.reference("4", "O. K. and L. C., A fully implicit algorithm, Journal of Computational Physics and Numerical Methods, p. 113381, 2024.");
                        citing = "2401.00001") === nothing
    @test K.cited_paper(jx, K.reference("3", "The book \"Journal of Computational Physics and Numerical Methods\", Springer."); citing = "2401.00001") ==
          ("doc-journal", :title)

    # A page lists its references, names those in the knowledge base, and a cited paper lists who cites it.
    K.store_parse!(kb, "2401.00001", K.ParsedPaper(1, [
        K.Piece(:heading, 1, (0.0, 0.0, 0.0, 0.0), "References", 1, 1, ""),
        K.Piece(:reference, 1, (0.0, 0.0, 0.0, 0.0), "[1] T. Ames et al., Mar. Biol. 57, 066001 (2017). [2] Someone, Elsewhere 1, 2 (2000).", 1, 0, "")],
        [K.Section(1, 1, "", "References", "References", 1, 1)]))
    data = K.paper_json(K.site_paper(kb, "2401.00001"; related = false))
    @test only(data["sections"])["references"] && length(data["references"]) == 2 && data["references"][2]["label"] == "2" &&
          startswith(data["references"][2]["text"], "Someone")
    @test [(h["slug"], h["title"], h["label"]) for h in data["here"]] == [("2401-00005", "Untitled in the citation", "1")]
    site, public = mktempdir(), mktempdir()
    written = write_site(kb, site, public; related = false)
    cited = K.JSON.parsefile(joinpath(public, "kb-data", "papers", "2401-00005.json"))["cited_by"]
    @test [(c["slug"], c["title"]) for c in cited] == [("2401-00001", "Citing paper")]
    # Who cites a paper, for agents, found without reading every paper's references.
    @test [(c.doc_id, c.label) for c in K.citing_papers(kb, "2401.00005")] == [("2401.00001", "1")]
    @test isempty(K.citing_papers(kb, "2401.00002"))
    @test K.site_from_json(K.site_json(written)) == written          # what the service wrote, as a build process reads it
    close(kb)
end

@zset "fetched references" begin
    # Semantic Scholar's entries: an arXiv DOI says no more than the arXiv id, other DOIs as DOIs compare.
    r = K.s2_reference(Dict("externalIds" => Dict("ArXiv" => "2401.00002", "DOI" => "10.48550/arXiv.2401.00002"), "title" => "Fast surveys of reefs",
                            "year" => 2024, "authors" => [Dict("name" => "Bea Bard")]))
    @test r == (arxiv = "2401.00002", doi = nothing, title = "Fast surveys of reefs", authors = ["Bea Bard"], year = 2024)
    @test K.s2_reference(Dict("externalIds" => Dict("DOI" => "10.1063/5.0015420"), "title" => nothing, "authors" => [])).doi == "10.1063/5.0015420"
    @test K.s2_reference(Dict("externalIds" => nothing, "title" => "Unresolved", "authors" => nothing)) ==
          (arxiv = nothing, doi = nothing, title = "Unresolved", authors = String[], year = nothing)

    kb = open_kb(temp_config(; layers = Layer[]))
    for (id, title, doi) in (("2401.00001", "Read by its abstract", missing), ("2401.00002", "Fast surveys of reefs", missing),
                             ("doc-upload", "An uploaded paper", "10.1000/up.1"), ("2401.00009", "Unknown anywhere", missing))
        K.execute!(kb, """INSERT INTO papers (doc_id, title, doi, authors, added_at, metadata_at, kind)
                          VALUES (?, ?, ?, '["Ada Lovelace"]', ?, ?, 'paper')""", (id, title, doi, K.now_iso(), K.now_iso()))
    end
    ref(; arxiv = nothing, doi = nothing, title = "", year = 2020) = (; arxiv, doi, title, authors = ["Cy Chen"], year)
    answers(pairs) = (; found = K.Answers(pairs), error = "")
    asked = Vector{String}[]
    s2(ids; _...) = (push!(asked, collect(ids));
                     answers(i => i == "ARXIV:2401.00001" ? [ref(arxiv = "2401.00002", title = "Fast surveys of reefs"), ref(doi = "10.1/x", title = "Elsewhere")] :
                                  i == "ARXIV:2401.00009" ? K.FetchedReference[] : nothing for i in ids))
    oa_asked = Vector{String}[]
    openalex(dois; _...) = (push!(oa_asked, collect(dois));
                            answers(d => d == "10.1000/up.1" ? [ref(arxiv = "2401.00002", title = "Fast surveys of reefs")] : nothing for d in dois))
    ids = ["2401.00001", "2401.00002", "doc-upload", "2401.00009"]
    @test K.fetch_references!(kb, ids; s2, openalex) == (found = 2, unanswered = 0, error = "")
    @test sort(only(asked)) == ["ARXIV:2401.00001", "ARXIV:2401.00002", "ARXIV:2401.00009", "DOI:10.1000/up.1"]
    # Those Semantic Scholar has no list for are asked of OpenAlex, an arXiv paper by its arXiv DOI.
    @test sort(only(oa_asked)) == ["10.1000/up.1", "10.48550/arxiv.2401.00002", "10.48550/arxiv.2401.00009"]
    refs = K.paper_references(kb, "2401.00001")
    @test [(r.label, r.arxiv, r.doi, r.cites) for r in refs] == [("1", "2401.00002", nothing, "2401.00002"), ("2", nothing, "10.1/x", nothing)]
    @test refs[1].text == "Cy Chen (2020). Fast surveys of reefs"
    @test only(K.paper_references(kb, "doc-upload")).cites == "2401.00002"
    @test sort([c.doc_id for c in K.citing_papers(kb, "2401.00002")]) == ["2401.00001", "doc-upload"]
    @test isempty(K.paper_references(kb, "2401.00009"))
    # Their links read as their lists say, after which nothing is behind (asked as reading them goes by).
    @test K.links_behind(kb) && K.read_links!(kb) > 0 && !K.links_behind(kb)
    # Asked again: those with a list, and those with none found lately, are skipped; `force` asks again.
    @test K.fetch_references!(kb, ids; s2, openalex).found == 0 && length(asked) == 1
    @test K.fetch_references!(kb, ["2401.00001"]; s2, openalex, force = true).found == 1 && last(asked) == ["ARXIV:2401.00001"]
    @test length(K.paper_references(kb, "2401.00001")) == 2                    # replaced, not added to

    # A service down, or answering wrongly, costs nothing kept: those it did not answer for keep their
    # lists and are asked again, and it is left alone for a while.
    empty!(K.RESTING)
    down(_...; _...) = error("connection refused")
    r = K.s2_references(["ARXIV:2401.00001"]; post = down)
    @test isempty(r.found) && occursin("connection refused", r.error) && K.resting("Semantic Scholar")
    @test occursin("not asked", K.s2_references(["ARXIV:2401.00001"]; post = (ids; _...) -> error("asked")).error)
    empty!(K.RESTING)
    @test occursin("unexpected form", K.s2_references(["ARXIV:1", "ARXIV:2"]; post = (ids; _...) -> Dict("message" => "Too Many Requests")).error)
    empty!(K.RESTING)
    @test K.s2_references(["ARXIV:1", "ARXIV:2", "ARXIV:3"];
                          post = (ids; _...) -> [nothing, Dict("paperId" => "x"), Dict("references" => [Dict("title" => 3), "junk"])]).found ==
          K.Answers("ARXIV:1" => nothing, "ARXIV:2" => K.FetchedReference[], "ARXIV:3" => [(arxiv = nothing, doi = nothing, title = "", authors = String[], year = nothing)])
    empty!(K.RESTING)
    @test occursin("unexpected form", K.openalex_references(["10.1/a"]; get_works = (q; _...) -> Dict("error" => "x")).error)
    empty!(K.RESTING)
    nowhere(ids; _...) = (; found = K.Answers(), error = "Semantic Scholar: connection refused")
    @test K.fetch_references!(kb, ["2401.00001", "2401.00002"]; s2 = nowhere, openalex = nowhere, force = true) ==
          (found = 0, unanswered = 2, error = "Semantic Scholar: connection refused; Semantic Scholar: connection refused")
    @test length(K.paper_references(kb, "2401.00001")) == 2                    # kept
    # Semantic Scholar down, OpenAlex answering: its lists are kept, and those it has none for are
    # not taken to have none, as Semantic Scholar was not asked.
    stamp(id) = only(K.query(kb, "SELECT f.fetched_at AS at FROM references_fetched f JOIN papers p ON p.id = f.paper_id WHERE p.doc_id = ?", (id,))).at
    before = stamp("2401.00002")
    sleep(1.1)                                                                 # a later time, were it kept again
    @test K.fetch_references!(kb, ["doc-upload", "2401.00002"]; s2 = nowhere, openalex, force = true) ==
          (found = 1, unanswered = 1, error = "Semantic Scholar: connection refused")
    @test stamp("2401.00002") == before && stamp("doc-upload") != before
    # A key that cannot be read is said, and the lists fetched without one.
    was = kb.config
    kb.config = K.Config(; data_dir = was.data_dir, semantic_scholar_key = "env:ZEMI_TEST_NO_SUCH_KEY", layers = Layer[])
    keys_given = String[]
    keyed(ids; key = "", _...) = (push!(keys_given, key); s2(ids))
    r = K.fetch_references!(kb, ["2401.00001"]; s2 = keyed, openalex, force = true)
    @test r.found == 1 && keys_given == [""] && occursin("ZEMI_TEST_NO_SUCH_KEY", r.error)
    kb.config = was
    # A list in the paper's own text is the one it shows.
    K.store_parse!(kb, "2401.00001", K.ParsedPaper(1, [
        K.Piece(:heading, 1, (0.0, 0.0, 0.0, 0.0), "References", 1, 1, ""),
        K.Piece(:reference, 1, (0.0, 0.0, 0.0, 0.0), "[1] B. Bard, Fast surveys of reefs, arXiv:2401.00002 (2024). [2] Someone, Elsewhere 1, 2 (2000).", 1, 0, "")],
        [K.Section(1, 1, "", "References", "References", 1, 1)]))
    @test startswith(first(K.paper_references(kb, "2401.00001")).text, "B. Bard")
    close(kb)
end

@zset "studies" begin
    HTTP, JSON = K.HTTP, K.JSON
    dir = mktempdir()
    write(joinpath(dir, "study.toml"), """
        title = "Restoration"
        question = "What has been done?"
        audience = "A newcomer."
        context = "Notebooks and a cluster."
        [[themes]]
        name = "Restoration methods"
        description = "Coral gardening and larval reseeding."
        queries = ["coral gardening"]
        arxiv = ["abs:restoration"]
        [[themes]]
        name = "AI, computation & GPUs"
        queries = ["surrogate"]
        arxiv = ["abs:GPU"]
        [[syntheses]]
        name = "Overview"
        slug = "overview"
        instructions = "Answer the question."
        """)
    study = load_study(dir)
    @test study.audience == "A newcomer." && [K.slugify(t.name) for t in study.themes] == ["restoration-methods", "ai-computation-gpus"]
    @test only(study.syntheses).slug == "overview"

    # Overlaps and crossings between themes.
    paper(id, year; page = "papers/$(K.page_slug(id)).md") =
        K.EvidencePaper(; id, title = "Paper $id", authors = ["A. Author"], year, strength = 1.0, queries = 1, passages = K.Passage[], page)
    ev = [study.themes[1] => [paper("2401.00001", "2024"), paper("2401.00002", "2023")],
          study.themes[2] => [paper("2401.00002", "2023"), paper("2401.00003", "2023")]]
    @test theme_overlaps(ev) == [2 1; 1 2]
    @test [(c.paper.id, c.themes) for c in crossings(ev, "Restoration methods")] == [("2401.00002", ["AI, computation & GPUs"])]
    @test theme_timeline(ev)[2] == ("AI, computation & GPUs" => [("2023", 2)])

    # Candidates: what the searches find that the knowledge base lacks, with the themes that found it.
    meta(id) = K.PaperMeta(; doc_id = id, version = "v1", title = "On $id", abstract = "", authors = String[],
                           published = "2024-01-01", updated = "2024-01-01", primary_category = "physics.ao-ph", categories = String[])
    kb = open_kb(temp_config(; layers = Layer[], ollama_url = "http://127.0.0.1:1"))
    add_papers!(kb, ["2401.00001"])
    fake(q, c; max_results) = q == "abs:restoration" ? [meta("2401.00001"), meta("2401.00009")] : [meta("2401.00009"), meta("2401.00008")]
    cands = find_candidates(kb, study; search = fake)
    @test [c.meta.doc_id for c in cands] == ["2401.00009", "2401.00008"] && all(c -> isnan(c.similarity), cands)
    @test only(c.themes for c in cands if c.meta.doc_id == "2401.00009") == ["Restoration methods", "AI, computation & GPUs"]

    # Drafts: written by the summarizer, kept while their inputs stand, never over an edit.
    asked = Ref(0)
    port = 19000 + rand(0:999)
    chat = HTTP.serve!("127.0.0.1", port) do req
        HTTP.URI(req.target).path == "/v1/models" && return HTTP.Response(200, "{}")
        asked[] += 1
        reply = "A section citing [arXiv:2401.00001] and [arXiv:2999.99999]."
        HTTP.Response(200, JSON.json(Dict("choices" => [Dict("message" => Dict("content" => reply))])))
    end
    try
        s = Summarizer(; name = "writer", url = "http://127.0.0.1:$port/v1", model = "m")
        kb2 = open_kb(temp_config(; layers = Layer[], summarizers = [s], summarizer = "writer", code_summarizer = "writer", judge = "writer"))
        add_papers!(kb2, ["2401.00001"])
        K.execute!(kb2, "UPDATE papers SET title = 'Paper one', authors = '[\"Ada Lovelace\"]', published = '2024-01-02', abstract = 'About it.'")
        theme = study.themes[1]
        papers = [paper("2401.00001", "2024")]
        @test draft_theme!(kb2, study, theme, papers).written && asked[] == 1
        @test draft_theme!(kb2, study, theme, papers).reason == "up to date" && asked[] == 1
        @test draft_theme!(kb2, study, theme, papers; force = true).written && asked[] == 2
        path = joinpath(dir, "restoration-methods.md")
        write(path, read(path, String) * "\nMy own note.\n")
        @test draft_theme!(kb2, study, theme, papers; force = true).reason == "edited since it was drafted" && asked[] == 2
        @test draft_synthesis!(kb2, study, only(study.syntheses)).written && asked[] == 3
        shown = draft_markdown(kb2, study, "restoration-methods")
        @test occursin("[@arXiv:2401.00001]", shown) && occursin("(arXiv:2999.99999)", shown)
        bib = read(write_study_bib(kb2, study), String)
        @test occursin("@article{arXiv:2401.00001,", bib) && occursin("author = {Lovelace, Ada}", bib)
        @test occursin("journal = {arXiv preprint arXiv:2401.00001}", bib)
        @test occursin("docpage = {kb/papers/2401-00001.md}", bib) && occursin("url = {https://arxiv.org/abs/2401.00001}", bib)
        @test !occursin("2999.99999", bib)                                                   # not in the knowledge base
        md(x) = sprint(show, MIME("text/markdown"), x)
        text = study_text(kb2, study, "restoration-methods")
        @test md(text) == shown && sprint(show, MIME("text/plain"), text) == shown          # whole, either way
        @test occursin("Not drafted yet", md(study_text(kb2, study, "missing")))
        table = md(papers_table(kb2, papers))
        @test occursin("| [Paper 2401.00001](slate-docpage:kb/papers/2401-00001.md) · Author | abstract |", table)
        @test occursin("2401-00002.md", md(crossings_table(ev, "Restoration methods")))
        @test K.document_page_source(kb2, "2401.00001") == "papers/2401-00001.md"
        @test occursin("| Paper 2401.00001 · Author | abstract |", md(papers_table(kb2, [paper("2401.00001", "2024"; page = nothing)])))
        @test startswith(md(overlaps_table(ev)), "| | Restoration methods | AI, computation & GPUs |")
        @test occursin("My own note.", shown)
        close(kb2)
    finally
        close(chat)
    end
    close(kb)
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

@zset "a database that missed the explore page's tables gets them" begin
    c = temp_config(layers = Layer[])
    kb = open_kb(c)
    tables(kb) = Set(String(r.name) for r in K.query(kb, "SELECT name FROM sqlite_master WHERE type = 'table'"))
    # As one migrated while another migration was also numbered 25: past 26 without the links' tables.
    foreach(t -> K.execute!(kb, "DROP TABLE $t"), ("document_links", "document_links_read"))
    foreach(sql -> K.execute!(kb, sql), K.MIGRATIONS[28])
    @test issubset(["document_links", "document_links_read", "document_pairs", "cite_aliases"], tables(kb))
    @test K.read_links!(kb) == 0
    close(kb)
end

@zset "exploring the knowledge base" begin
    JSON = K.JSON
    kb = open_kb(temp_config(; layers = Layer[], qdrant_url = "http://127.0.0.1:1"))
    for (id, title, journal) in (("2401.00001", "Citing paper", missing), ("2401.00002", "Fast surveys of reefs", missing),
                                 ("2401.00005", "Untitled in the citation", "Mar. Biol. 57 (2017) 066001"))
        K.execute!(kb, """INSERT INTO papers (doc_id, title, journal_ref, authors, added_at, metadata_at, kind, published)
                          VALUES (?, ?, ?, '["Tomi Ames"]', ?, ?, 'paper', '2017-03-01')""", (id, title, journal, K.now_iso(), K.now_iso()))
    end
    K.store_parse!(kb, "2401.00001", K.ParsedPaper(1, [
        K.Piece(:heading, 1, (0.0, 0.0, 0.0, 0.0), "References", 1, 1, ""),
        K.Piece(:reference, 1, (0.0, 0.0, 0.0, 0.0), "[1] T. Ames et al., Mar. Biol. 57, 066001 (2017). [2] B. Bard, Later work, arXiv:2401.00006 (2024).", 1, 0, "")],
        [K.Section(1, 1, "", "References", "References", 1, 1)]))
    note(text) = first(K.put_record!(kb, "upload", (; key = "reef notes", title = "Reef notes", date = "2026-10-01",
                                                    sections = ["Notes" => text]); read = false))
    rec = note("As @[Fast surveys](paper:2401.00002) found.")
    K.execute!(kb, "UPDATE papers SET access = 'open' WHERE doc_id = ?", (rec,))
    links() = Set((String(r.a), String(r.b), String(r.kind)) for r in K.query(kb, """
        SELECT f.doc_id AS a, t.doc_id AS b, l.kind FROM document_links l JOIN papers f ON f.id = l.from_id JOIN papers t ON t.id = l.to_id"""))
    # The links people made: a paper's references to papers here, a record's references; read once each.
    @test K.links_behind(kb) && K.read_links!(kb) == 4 && !K.links_behind(kb)
    @test links() == Set([("2401.00001", "2401.00005", "cites"), (rec, "2401.00002", "refers")])
    @test K.read_links!(kb) == 0
    # A paper new here is found in the references of those read before it; an edited record is read again.
    K.execute!(kb, "INSERT INTO papers (doc_id, title, added_at, kind) VALUES ('2401.00006', 'Later work', ?, 'paper')", (K.now_iso(),))
    @test note("Unlike @[Untitled](paper:2401.00005).") == rec && K.read_links!(kb) == 2
    @test links() == Set([("2401.00001", "2401.00005", "cites"), ("2401.00001", "2401.00006", "cites"), (rec, "2401.00005", "refers")])

    # The map, as `explore_map!` writes it, and a note of Ada's alone.
    ada = Int(K.scalar(kb, "INSERT INTO users (email, name, created_at) VALUES ('ada@x.org', 'Ada', ?) RETURNING id", (K.now_iso(),)))
    bea = Int(K.scalar(kb, "INSERT INTO users (email, name, created_at) VALUES ('bea@x.org', 'Bea', ?) RETURNING id", (K.now_iso(),)))
    mine = first(K.put_record!(kb, "upload", (; key = "diary", title = "Diary", date = "2026-10-02", sections = ["Notes" => "Mine."]); read = false))
    K.execute!(kb, "UPDATE papers SET access = 'private' WHERE doc_id = ?", (mine,))
    K.execute!(kb, "INSERT INTO document_holders (paper_id, user_id) VALUES (?, ?)", (K.paper_id(kb, mine), ada))
    place(near) = Dict("x" => [0.1, 0.2], "p" => [0.1, 0.2, 0.3], "ux" => [0.3, 0.4], "up" => [0.3, 0.4, 0.5], "c" => 1, "k" => 0.8, "near" => near)
    reefs = [Dict("id" => 1, "name" => "Reefs", "description" => "")]
    write(K.explore_path(kb.config), JSON.json(Dict("version" => 3, "input_sha" => "", "built_at" => "then", "layer" => "l", "views" => Dict(
        "all" => Dict("clusters" => [reefs; Dict("id" => 2, "name" => "", "description" => "", "closed_name" => "diary")],
                      "docs" => Dict("2401.00001" => place([["2401.00002", 0.9], [rec, 0.6]]),
                                     "2401.00002" => merge(place([["2401.00001", 0.9], [mine, 0.7]]),
                                                           Dict("nd" => [["2401.00001", 0.9], [mine, 0.7], ["2401.00005", 0.5]])),
                                     rec => merge(place([["2401.00005", 0.8]]), Dict("lib" => [["2401.00002", 0.55]])), mine => merge(place([["2401.00002", 0.7]]), Dict("c" => 2)))),
        "read" => Dict("clusters" => reefs, "docs" => Dict("2401.00001" => place([])))))))
    K.execute!(kb, """INSERT INTO watch (doc_id, title, authors, abstract, published, category, score, area, area_score, nearest, found_at, relevance)
                      VALUES ('2401.00002', 'Fast surveys of reefs', '[]', 'On reefs.', '2017-03-01', 'q-bio', 0.5, 'Reefs', 0.5, '[]', ?, 2)""", (K.now_iso(),))
    as(uid) = K.Caller(uid, "Someone", "x@x.org", Set(["read", "library", "tasks.view"]), :session, nothing)
    ids(g) = Set(n["id"] for n in g["nodes"])
    graph(who; kw...) = K.explore_graph(kb, who; abstracts = true, kw...)
    pairs(g, key) = Set(Tuple(sort([g["nodes"][e[1]+1]["id"], g["nodes"][e[2]+1]["id"]])) for e in g[key])
    g = graph(as(ada))
    @test ids(g) == Set(["2401.00001", "2401.00002", "2401.00005", "2401.00006", rec, mine])
    # Nearest by meaning, once a pair, saying whether a link joins them already.
    near = Dict(Tuple(sort([g["nodes"][e[1]+1]["id"], g["nodes"][e[2]+1]["id"]])) => (e[3], e[4]) for e in g["similar"])
    @test near[("2401.00001", "2401.00002")] == (0.9, false) && near[Tuple(sort(["2401.00005", rec]))] == (0.8, true)
    # A document's deeper list of nearest, asked for alone: of what the caller sees, on the map drawn.
    deep(who, id; abstracts = true) = [p[1] for p in K.explore_near(kb, who, id; abstracts)]
    @test deep(as(ada), "2401.00002") == ["2401.00001", mine, "2401.00005"]
    @test deep(as(bea), "2401.00002") == ["2401.00001", "2401.00005"]                 # another's private paper left out
    @test isempty(deep(as(bea), mine)) && isempty(deep(as(ada), "2401.00002"; abstracts = false))  # unseen; not on that map
    @test near[Tuple(sort(["2401.00002", rec]))] == (0.55, false)                   # a note's nearest in the library
    @test pairs(g, "links") == Set([("2401.00001", "2401.00005"), ("2401.00001", "2401.00006"), Tuple(sort([rec, "2401.00005"]))])
    n1 = only(n for n in g["nodes"] if n["id"] == "2401.00001")
    @test n1["x"] == [0.1, 0.2] && n1["ux"] == [0.3, 0.4] && n1["cluster"] == 1 && n1["year"] == "2017" && n1["date"] == "2017-03-01" && n1["links"] == 2 && first(g["clusters"])["name"] == "Reefs"
    @test !haskey(only(n for n in g["nodes"] if n["id"] == "2401.00006"), "x")         # linked, not placed: no vector
    # A paper whose arXiv record has not come has no page on the site yet: its page is arXiv's.
    @test only(n for n in g["nodes"] if n["id"] == "2401.00006")["page"] == "https://arxiv.org/abs/2401.00006" &&
          !startswith(n1["page"], "https://arxiv.org")
    @test K.explore_node(kb, as(ada), "2401.00006")["page"] == "https://arxiv.org/abs/2401.00006"
    # A note with no summary is shown by the opening of its text; a paper by its abstract.
    card = K.explore_node(kb, as(ada), rec)
    @test card["summary"] == "" && occursin("Untitled", card["excerpt"]) && K.explore_node(kb, as(ada), "2401.00002")["excerpt"] == ""
    # How central each is to its cluster, and the watch's rating where the watch judged it.
    @test n1["central"] == 0.8 && !haskey(n1, "rating") && only(n for n in g["nodes"] if n["id"] == "2401.00002")["rating"] == 2
    own = only(n for n in g["nodes"] if n["id"] == mine)
    @test own["mine"] && own["access"] == "private" && !n1["mine"] && n1["access"] == "open"
    # Pairs judged from the suggestions: related ones linked as a person's, others no longer suggested.
    judged(g) = Dict(Tuple(sort([g["nodes"][e[1]+1]["id"], g["nodes"][e[2]+1]["id"]])) => (e[4], e[5]) for e in g["similar"])
    K.judge_pair!(kb, as(ada), "2401.00002", "2401.00001", true)
    K.judge_pair!(kb, as(ada), mine, "2401.00002", false)
    g = graph(as(ada))
    @test ("2401.00001", "2401.00002") in pairs(g, "links") && judged(g)[("2401.00001", "2401.00002")] == (true, false)
    @test judged(g)[Tuple(sort([mine, "2401.00002"]))] == (false, true)
    @test !(("2401.00001", "2401.00002") in pairs(graph(as(ada); links = ("cites",)), "links"))
    K.judge_pair!(kb, as(ada), "2401.00001", "2401.00002", nothing)
    @test judged(graph(as(ada)))[("2401.00001", "2401.00002")] == (false, false)
    # Only of documents one sees, and not of one with itself.
    @test_throws K.Refusal K.judge_pair!(kb, as(bea), mine, "2401.00002", true)
    @test_throws ErrorException K.judge_pair!(kb, as(ada), "2401.00002", "2401.00002", true)
    # A note's nearest in the library, kept though other notes are nearer, are pairs too.
    X = K.unit_columns([1.0 0.9 0.0 0.8; 0.0 0.1 1.0 0.6])
    @test K.nearest_library(X, [true, true, false, false], 1) == Dict(1 => [(4, X[:, 1]' * X[:, 4])], 2 => [(4, X[:, 2]' * X[:, 4])])
    @test isempty(K.nearest_library(X, falses(4), 1))
    # What a pair shares: the words both use that few others do; nothing of a document one may not see.
    @test K.shared_words(kb, as(ada), [(rec, "2401.00005")]) == [["untitled"]]
    @test K.shared_words(kb, as(bea), [(mine, "2401.00002")]) == [String[]]
    @test K.pair_words("Füße Reefs, the reef's surveys and Gauß's grass") == Set(["füße", "reef", "survey", "gauß", "grass"])
    # By default only the documents read in full, on their own map; one known by its abstract alone,
    # centred on, brings the rest.
    fully = Set(String(r.doc_id) for r in K.query(kb, "SELECT doc_id FROM papers p WHERE EXISTS (SELECT 1 FROM parses s WHERE s.paper_id = p.id)"))
    g0 = K.explore_graph(kb, as(ada))
    @test "2401.00001" in fully && !("2401.00002" in fully) && ids(g0) == intersect(ids(g), fully)
    @test !g0["abstracts"] && g0["abstract_only"] == length(setdiff(Set(["2401.00001", "2401.00002", rec, mine]), fully)) && all(n -> n["read"], g0["nodes"])
    @test K.explore_graph(kb, as(ada); center = "2401.00002")["abstracts"]
    # Another's private note is no node of theirs, nor anyone's neighbour.
    gb = graph(as(bea))
    @test !(mine in ids(gb)) && !any(p -> mine in p, pairs(gb, "similar"))
    # A cluster no open document names is labelled by its titles only for one who sees them all.
    @test [cl["name"] for cl in g["clusters"]] == ["Reefs", "diary"] && [cl["name"] for cl in gb["clusters"]] == ["Reefs", ""]
    # Around one document, a step or two; the most linked kept past a limit; only some kinds of link.
    @test ids(graph(as(ada); center = "2401.00005")) == Set(["2401.00005", "2401.00001", rec])
    @test ids(graph(as(ada); center = "2401.00005", depth = 2)) == Set(["2401.00005", "2401.00001", rec, "2401.00002", "2401.00006"])
    @test "2401.00001" in ids(graph(as(ada); limit = 1))
    @test pairs(graph(as(ada); links = ("refers",)), "links") == Set([Tuple(sort([rec, "2401.00005"]))])
    # A finding is a node of those who see its project, linked to its evidence.
    me = K.person("Ada")
    K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = me)
    f = K.create_finding!(kb, "RF", "Surveys are fast"; evidence = [(; kind = "paper", target = "2401.00002")], by = me)
    g = graph(as(ada))
    @test f == "RF-F1" && "RF-F1" in ids(g) && ("2401.00002", "RF-F1") in pairs(g, "links")
    @test !("RF-F1" in ids(graph(as(bea))))
    @test ids(graph(as(ada); project = "RF")) == Set(["RF-F1", "2401.00002"])
    # A finding resting on a task or on another finding stands beside the documents those reach; findings
    # whose links reach no document have no place on the map and are left out.
    t = K.create_task!(kb, "RF", "Count the reefs"; by = me)
    K.link_task!(kb, t, "paper", "2401.00002"; by = me)
    on_task = K.create_finding!(kb, "RF", "Counting takes a day"; task = t, by = me)
    on_finding = K.create_finding!(kb, "RF", "Surveys stay fast"; evidence = [(; kind = "finding", target = f)], by = me)
    lone = K.create_finding!(kb, "RF", "Reefs are loud"; by = me)
    on_lone = K.create_finding!(kb, "RF", "So are their fish"; evidence = [(; kind = "finding", target = lone)], by = me)
    g = graph(as(ada); kinds = ("paper", "record", "code", "resource", "finding", "task"))     # as the explore page asks
    @test issubset([t, on_task, on_finding], ids(g)) && isdisjoint([lone, on_lone], ids(g))
    @test Tuple(sort([t, on_task])) in pairs(g, "links") && Tuple(sort([f, on_finding])) in pairs(g, "links")
    # A document's card: a paper's own details, a watched paper's from the watch; another's note is none.
    K.execute!(kb, "UPDATE papers SET abstract = 'Surveys, fast.' WHERE doc_id = '2401.00002'")
    K.execute!(kb, """INSERT INTO watch (doc_id, title, authors, abstract, published, category, score, area, area_score, nearest, found_at)
                      VALUES ('2401.00006', 'Later work, watched', '["Bo Bard"]', 'Later.', '2024-01-02', 'q-bio', 0.5, '', 0, '[]', ?)""", (K.now_iso(),))
    card(id, who = ada) = K.handle(kb, K.HTTP.Request("GET", "/api/graph/node?id=$id"), as(who))
    c2 = JSON.parse(String(card("2401.00002").body))
    @test c2["title"] == "Fast surveys of reefs" && c2["abstract"] == "Surveys, fast." && c2["authors"] == ["Tomi Ames"] && !c2["read"]
    c6 = JSON.parse(String(card("2401.00006").body))
    @test c6["title"] == "Later work" && c6["abstract"] == "Later." && c6["authors"] == ["Bo Bard"] && c6["published"] == "2024-01-02"
    @test card(mine).status == 200 && card(mine, bea).status == 404 && card("2401.09999").status == 404
    # A static copy's map, as one not signed in sees it: no one's private note, no finding; a card for each
    # document, with its nearest on each map and its page's path on the site.
    public = mktempdir()
    static(f) = JSON.parsefile(joinpath(public, "kb-data", "explore", f))
    cards = K.write_explore_site!(kb, public)
    sa = static("all.json")
    @test ids(sa) == Set(["2401.00001", "2401.00002", "2401.00005", "2401.00006", rec]) && cards == length(ids(sa))
    @test issubset(ids(static("read.json")), ids(sa)) && !isfile(joinpath(public, "kb-data", "explore", "docs", K.page_slug(mine) * ".json"))
    s2 = static("docs/2401-00002.json")
    @test s2["abstract"] == "Surveys, fast." && s2["page"] == "papers/2401-00002" && startswith(s2["cite"], "[@")
    @test s2["near"]["all"] == [["2401.00001", 0.9], ["2401.00005", 0.5]] && isempty(s2["near"]["read"])
    @test static("docs/2401-00006.json")["page"] == "https://arxiv.org/abs/2401.00006"
    @test only(n for n in sa["nodes"] if n["id"] == "2401.00001")["page"] == "papers/2401-00001"
    # Through the API, which starts reading the links behind; the map is made only where Qdrant
    # answers (here none: nothing more to do once the links are read).
    @test K.links_behind(kb) && !K.can_map(kb)
    r = K.handle(kb, K.HTTP.Request("GET", "/api/graph?center=2401.00005&links=cites,refers"), as(ada))
    got = JSON.parse(String(r.body))
    @test r.status == 200 && length(got["nodes"]) == 3 && got["job"] !== nothing && got["least"] == K.SUBSET_LEAST[]
    wait(K.EXPLORE_JOB[].done)
    @test !K.links_behind(kb) && K.explore_soon!(kb) === nothing
    # With no map yet, and a job to say so.
    rm(K.explore_path(kb.config))
    K.execute!(kb, "DELETE FROM document_links_read")
    r = K.handle(kb, K.HTTP.Request("GET", "/api/graph?abstracts=1"), as(ada))
    got = JSON.parse(String(r.body))
    @test r.status == 200 && got["job"] !== nothing && got["built_at"] === nothing && !isempty(got["links"])
    wait(K.EXPLORE_JOB[].done)
    @test K.handle(kb, K.HTTP.Request("GET", "/api/graph?project=NONE"), as(bea)).status == 200
    close(kb)
end

@zset "groups a layout leaves far apart are brought in" begin
    rng = K.Random.MersenneTwister(4)
    a = randn(rng, 40, 2) .* 0.05
    b = [50.0 0.0; 50.01 0.01]                                      # two documents far off on one side, together
    Y = K.packed([a; b])
    middle = vec(sum([a; b]; dims = 1) ./ 42)
    radius = sort([sqrt(sum(abs2, r .- middle)) for r in eachrow([a; b])])[38]
    gap = minimum(sqrt(sum(abs2, Y[i, :] .- Y[j, :])) for i in 1:40, j in 41:42)
    @test isapprox(gap, 0.2 * radius; rtol = 0.01)                  # brought in, still apart
    @test Y[1:40, :] == a && Y[41:42, :] .- Y[41, :]' ≈ b .- b[1, :]'   # each group as it was, the far one moved whole
    @test Y[41, 1] > maximum(a[:, 1])                               # on the side it was
    @test K.packed(a) == a                                          # one group: nothing moves
    many = randn(rng, 12, 2) .* 0.05 .+ [50.0 0.0]                  # a whole topic far off keeps its place
    @test K.packed([a; many]) == [a; many]
end

@zset "landscape" begin
    HTTP, JSON = K.HTTP, K.JSON
    qdrant, colls, qport = standin_qdrant()
    # A stand-in for the embedding and chat APIs: a text's vector counts its topic words, so papers on
    # one topic sit together, and the namer names each group it is asked about.
    topics = ["coral", "kelp", "engineering"]
    vectorize(text) = [[Float64(count(w, lowercase(text))) for w in topics]; 0.05 * (hash(text) % 7)]
    asked = Ref(0)
    eport = 19000 + rand(0:999)
    service = HTTP.serve!("127.0.0.1", eport) do req
        path = HTTP.URI(req.target).path
        path == "/v1/models" && return HTTP.Response(200, "{}")
        body = JSON.parse(String(req.body))
        if path == "/v1/embeddings"
            HTTP.Response(200, JSON.json(Dict("data" => [Dict("index" => i - 1, "embedding" => vectorize(t))
                                                         for (i, t) in enumerate(body["input"])])))
        elseif path == "/v1/chat/completions"
            asked[] += 1
            prompt = string(body["messages"][end]["content"])
            groups = [parse(Int, m.captures[1]) for m in eachmatch(r"Group (\d+) \(", prompt)]
            reply = Dict("groups" => [Dict("group" => j, "name" => "Group $j", "description" => "Papers of group $j.") for j in groups])
            HTTP.Response(200, JSON.json(Dict("choices" => [Dict("message" => Dict("content" => JSON.json(reply)))])))
        else
            HTTP.Response(404, "{}")
        end
    end
    saved = qdrant_state()
    try
        url = "http://127.0.0.1:$eport/v1"
        namer = Summarizer(; name = "namer", url, model = "m")
        c = temp_config(; qdrant_url = "http://127.0.0.1:$qport", layers = [Layer(; name = "paper-t", model = "m", unit = :paper, url)],
                        summarizers = [namer], summarizer = "namer", code_summarizer = "namer", judge = "namer",
                        group = K.Group(; focus_areas = [FocusArea("Corals", "coral"), FocusArea("Engineering", "engineering")]))
        kb = open_kb(c)
        topic_of = Dict{String,String}()
        for (t, topic) in enumerate(topics), i in 1:6
            id = "2609.$(lpad(10t + i, 5, '0'))"
            topic_of[id] = topic
            K.execute!(kb, """INSERT INTO papers (doc_id, title, abstract, added_at, kind, metadata_at, published)
                              VALUES (?, ?, ?, ?, 'paper', ?, '2025-0$i-01')""",
                       (id, "A $topic study, part $i", "On the $topic, and the $topic again.", K.now_iso(), K.now_iso()))
        end
        @test count(t -> t.action == :embed, sync_plan(kb)) == 18
        r = sync!(kb; arxiv = false, classify = false)
        @test r.embedded == 18 && isempty(r.failed) && r.landscape.changed && !any(t -> t.action == :embed, sync_plan(kb))
        d = r.landscape.data
        @test length(d["papers"]) == 18 && length(d["clusters"]) == 3 && asked[] == 1
        # The explore page's map, made in the same sync: every document placed on the map and in the space,
        # its nearest its own topic's, and its cluster the landscape's.
        m = K.read_explore(c)["views"]["all"]
        @test !haskey(K.read_explore(c)["views"], "read")                      # none read in full
        @test length(m["docs"]) == 18 && sort([cl["name"] for cl in m["clusters"]]) == sort([cl["name"] for cl in d["clusters"]])
        for (id, doc) in m["docs"]
            @test length(doc["near"]) == K.EXPLORE_NEIGHBOURS && all(topic_of[n[1]] == topic_of[id] for n in doc["near"][1:5])
            @test length(doc["nd"]) == 17 && doc["nd"][1:K.EXPLORE_NEIGHBOURS] == doc["near"]     # every other, nearest first
            @test length(doc["x"]) == 2 && length(doc["p"]) == 3 && all(v -> -1.3 <= v <= 1.3, [doc["x"]; doc["p"]])
            @test 0 < doc["k"] <= 1.0001
        end
        @test all(length(unique(m["docs"][id]["c"] for id in keys(topic_of) if topic_of[id] == t)) == 1 for t in topics)
        # Laid out by UMAP as well, each paper nearest one of its own topic there too.
        @test all(d -> length(d["ux"]) == 2 && length(d["up"]) == 3 && all(v -> -1.3 <= v <= 1.3, [d["ux"]; d["up"]]), values(m["docs"]))
        ux = Dict(id => d["ux"] for (id, d) in m["docs"])
        nearest_by_umap(id) = argmin(o -> o == id ? Inf : sum(abs2, ux[o] .- ux[id]), collect(keys(ux)))
        @test all(id -> topic_of[nearest_by_umap(id)] == topic_of[id], collect(keys(ux)))
        # And by PaCMAP.
        @test all(d -> length(d["px"]) == 2 && length(d["pp"]) == 3 && all(v -> -1.3 <= v <= 1.3, [d["px"]; d["pp"]]), values(m["docs"]))
        px = Dict(id => d["px"] for (id, d) in m["docs"])
        nearest_by_pacmap(id) = argmin(o -> o == id ? Inf : sum(abs2, px[o] .- px[id]), collect(keys(px)))
        @test all(id -> topic_of[nearest_by_pacmap(id)] == topic_of[id], collect(keys(px)))
        @test !K.explore_map!(kb).changed && !K.explore_stale(kb)
        # Documents a layout puts on one point are set a little apart, and the rest stay where they were.
        Y = reduce(vcat, [[4.0 4.0], [4.0 4.0], [4.0 4.0], [[Float64(i) Float64(j)] for i in 0:7 for j in 0:7]...])
        Z = K.spread(Y)                                                     # a grid a spacing apart, and three on (4, 4)
        on = [1, 2, 3, 3 + 8 * 4 + 5]                                       # those three, and the grid's (4, 4)
        moved = [sqrt(sum(abs2, Z[i, :] .- Y[i, :])) for i in axes(Y, 1)]
        @test minimum(sqrt(sum(abs2, Z[a, :] .- Z[b, :])) for a in on for b in on if a < b) >= 0.45
        @test maximum(moved) < 1 && all(moved[i] < 0.25 for i in axes(Y, 1) if !(i in on))  # the rest at most nudged
        # What the map can be coloured by. Two topics, papers a month apart from January, the third between
        # the topics, and a note by the first.
        sx = K.unit_columns([1.0 0.95 0.6 0.0 0.1 0.0 0.98; 0.0 0.1 0.6 1.0 0.95 0.9 0.0; 0.0 0.0 0.0 0.0 0.0 0.3 0.1])
        srows = [[(; id = "2601.0000$i", published = "2026-0$i-15") for i in 1:6]; (; id = "rec-the-note", published = missing)]
        sig = K.explore_signals(sx, srows, K.nearest_columns(sx, 3), K.nearest_columns(sx, 6), [1, 1, 1, 2, 2, 2, 1];
                                now = K.Dates.Date(2026, 6, 20))
        @test sig.bridge[3] > sig.bridge[1] && sig.bridge[1] == 0                       # between the topics
        @test sig.alone[1] < sig.alone[6] && all(0 .<= sig.alone .<= 1)                 # the first has a near twin
        @test sig.recent[1] == 0 && sig.recent[5] > 0                                   # June's paper is by the fifth
        @test isnan(sig.ahead[7]) && all(0 <= a <= 1 for a in sig.ahead[1:6])           # a note has no publication date
        @test first(sig.notes[1])[1] == 7 && isempty(sig.notes[7])                       # the note nearest the first
        # Without a landscape, clusters of the map's own, labelled by their titles' words.
        mv(K.landscape_path(c), K.landscape_path(c) * ".kept")
        @test K.explore_stale(kb)
        own = K.explore_map!(kb).data["views"]["all"]
        @test length(own["clusters"]) >= 2 && all(cl -> !isempty(cl["name"]) && !startswith(cl["name"], "Group "), own["clusters"])
        @test all(length(unique(own["docs"][id]["c"] for id in keys(topic_of) if topic_of[id] == t)) == 1 for t in topics)
        mv(K.landscape_path(c) * ".kept", K.landscape_path(c))
        @test K.explore_map!(kb).changed && !K.explore_stale(kb)
        # Each cluster is one topic, named by the namer, and each paper is nearest its own topic's area.
        for cl in d["clusters"]
            @test length(unique(topic_of[p["id"]] for p in d["papers"] if p["cluster"] == cl["id"])) == 1
            @test cl["named"] && startswith(cl["name"], "Group ") && cl["size"] == 6
        end
        area(id) = only(p["area"] for p in d["papers"] if p["id"] == id)
        @test area("2609.00011") == 1 && area("2609.00031") == 2
        relevance(topic) = maximum(p["relevance"] for p in d["papers"] if topic_of[p["id"]] == topic)
        @test relevance("kelp") < relevance("coral")
        @test all(0 <= p["x"] <= 1 && 0 <= p["y"] <= 1 for p in d["papers"])
        # Each paper is dated by when it was published, and when the group first had it.
        p11 = only(p for p in d["papers"] if p["id"] == "2609.00011")
        @test p11["published"] == "2025-01-01" && p11["added"] == first(K.now_iso(), 10)
        # Unchanged vectors: nothing is rebuilt. Rebuilt anyway, the clusters keep their names unasked.
        @test !landscape!(kb).changed && asked[] == 1
        again = landscape!(kb; force = true)
        @test again.changed && asked[] == 1 && sort([cl["name"] for cl in again.data["clusters"]]) == sort([cl["name"] for cl in d["clusters"]])
        @test read_landscape(c)["input_sha"] == d["input_sha"]
        # One saved in an older format is rebuilt when the service starts; a current one is left.
        @test K.upgrade_landscape(kb) === nothing
        write(K.landscape_path(c), JSON.json(Dict("papers" => [], "clusters" => [])))
        rm(K.changes_stamp(c); force = true)
        @test wait(K.upgrade_landscape(kb)).status == :done && read_landscape(c)["version"] == K.LANDSCAPE_VERSION && asked[] == 1
        @test isfile(K.changes_stamp(c))          # (the site served is refreshed with it)
        # Classifying a paper shows its relevance on the landscape.
        K.execute!(kb, "INSERT INTO classifications VALUES (?, 'namer', 'm', '{\"relevance\": 3, \"one_line\": \"Corals.\"}', ?)",
                   (K.paper_id(kb, "2609.00011"), K.now_iso()))
        classified = landscape!(kb)
        @test classified.changed && asked[] == 1 &&
              only(p for p in classified.data["papers"] if p["id"] == "2609.00011")["llm_relevance"] == 3
        d = classified.data
        @test K.keyword_label(["A coral study", "Coral polyps"], ["A kelp study", "A coral study", "Coral polyps"]) ==
              "coral · polyps"
        # A word in every cluster's titles names none of them.
        reefs = ["Learning coral reefs", "Coral learning", "Deep learning of coral", "Coral reefs"]
        reef_label = K.keyword_label(reefs, [reefs; ["Learning kelp", "Kelp learning", "Learning tides"]])
        @test !occursin("learning", reef_label) && startswith(reef_label, "coral")
        # A cluster of papers with no titles yet is left for later rather than named from its ids.
        untitled = K.name_clusters!(kb, [["2609.99901", "2609.99902"]], [String[]], ["2609.99901", "2609.99902"])
        @test asked[] == 1 && !only(untitled).named
        # Clusters as the communities of the nearest-neighbour graph: planted groups of uneven sizes found
        # as they are, their number not given, numbered by size; a group too small to keep joins the
        # nearest; finer at a higher resolution; and started from an earlier clustering, a document added
        # leaves the rest where they were.
        rng = K.Random.Xoshiro(7)
        centre = [vec(K.unit_columns(randn(rng, 64, 1))) for _ in 1:4]
        planted = [fill(1, 40); fill(2, 25); fill(3, 15); fill(4, 2)]
        X = K.unit_columns(reduce(hcat, [centre[g] .+ 0.04 .* randn(rng, 64) for g in planted]))
        assign, C = K.communities(X)
        @test sort(unique(assign)) == 1:3 && size(C) == (64, 3)
        @test [only(unique(assign[planted .== g])) for g in 1:3] == [1, 2, 3]          # each group whole, by size
        @test only(unique(assign[planted .== 4])) in 1:3                                # the two left over joined one
        @test length(unique(K.communities(X; resolution = 6.0)[1])) > 3
        Y = K.unit_columns([X centre[2] .+ 0.04 .* randn(rng, 64)])
        again, _ = K.communities(Y; from = [assign; 0])
        @test again[1:end-1] == assign && again[end] == assign[41]

        # The site draws it, and a consumer gets it with the dataset.
        site, public = mktempdir(), mktempdir()
        nav = write_site(kb, site, public; related = false)
        @test nav.landscape == "landscape.md" && occursin("<KBLandscape", read(joinpath(site, "landscape.md"), String))
        @test nav.explore == "explore.md" && occursin("<KBExplore", read(joinpath(site, "explore.md"), String))
        @test JSON.parsefile(joinpath(public, "landscape.json"))["input_sha"] == d["input_sha"]
        store = DirStore(mktempdir())
        publish!(kb; store)
        con = open_kb(temp_config(qdrant_url = "http://127.0.0.1:$qport", layers = Layer[], dataset = DatasetConfig(; role = :consume)))
        pull!(con; store)
        @test read_landscape(con.config)["input_sha"] == d["input_sha"]

        # Sync classifies a document as soon as it has read it, in the same sync.
        repo = mktempdir()
        write(joinpath(repo, "Tool.jl"), "\"Add two numbers.\"\nadd(a, b) = a + b\n")
        code = add_codebase!(kb, repo; name = "Tool")
        # A record read with it is a kind not classified: left out, not failed.
        rec, _ = K.put_record!(kb, "upload", (; key = "reef notes", title = "Reef notes", date = "2026-10-01",
                                              sections = ["Notes" => "The corals held."]); read = false)
        r = sync!(kb; arxiv = false)
        @test length(r.ingested) == 2 && all(x -> x.ok, r.ingested) && code in r.classified && !(rec in r.classified) && isempty(r.failed)
        @test K.scalar(kb, "SELECT classifier FROM classifications WHERE paper_id = ?", (K.paper_id(kb, code),)) == "namer"

        # Watching arXiv: new papers in the categories, placed against the focus areas and the library;
        # old ones, those already here and those already watched are passed over.
        meta(id, title, published) = K.PaperMeta(; doc_id = id, version = "v1", title, abstract = title, authors = ["A. Author"],
                                                 published, updated = published, primary_category = "physics.ao-ph", categories = String[])
        posted = [meta("2610.00001", "A new coral coral design", "2026-10-01"),
                  meta("2610.00002", "An engineering engineering review", "2026-09-30"),
                  meta("2609.00011", "Already here", "2026-10-01"),
                  meta("2601.00001", "An old coral paper", "2026-01-01")]
        cats = String[]
        list(cat, since, c) = (push!(cats, cat); @test since == K.Dates.Date(2026, 9, 25); posted)
        w = K.with_config(kb.config; watch_categories = ["physics.ao-ph"], watch_days = 7)
        wkb = K.KB(w, kb.db, kb.lock)
        now = K.Dates.DateTime(2026, 10, 2)
        @test watch!(wkb; list, now) == 2 && cats == ["physics.ao-ph"]
        got = watched(wkb)
        @test [p.id for p in got] |> sort == ["2610.00001", "2610.00002"]
        coral = only(p for p in got if p.id == "2610.00001")
        @test coral.area == "Corals" && topic_of[first(coral.nearest).id] == "coral" && length(coral.nearest) == 3
        @test only(p for p in got if p.id == "2610.00002").area == "Engineering"
        K.execute!(wkb, "DELETE FROM kv WHERE key = 'watch_checked_at'")
        @test watch!(wkb; list, now) == 0                                   # watched already
        @test !ismissing(K.scalar(wkb, "SELECT value FROM kv WHERE key = 'watch_checked_at'"))   # and checked, so not again at once
        add_papers!(kb, ["2610.00001"])
        @test [p.id for p in watched(wkb)] == ["2610.00002"]                # once added, not new any more
        # A group without focus areas places them by the library alone.
        bare = K.KB(K.with_config(w; group = K.Group()), kb.db, kb.lock)
        posted = [meta("2610.00003", "Another coral coral design", "2026-10-01")]
        @test watch!(bare; list, now) == 1
        lone = only(p for p in watched(bare) if p.id == "2610.00003")
        @test ismissing(lone.area) && ismissing(lone.area_score) && lone.score == first(lone.nearest).score
        @test only(x for x in K.watch_json(bare) if x["id"] == "2610.00003")["area"] === nothing
        # Those watched before the group changed are placed again for it, and rated again.
        @test ismissing(only(p for p in watched(bare) if p.id == "2610.00002").area)
        @test K.watch_regrouped!(bare) === nothing                         # placed for this group already
        K.execute!(kb, "UPDATE watch SET relevance = 1, reason = 'Peripheral.', judged_by = 'j'")
        @test watch!(wkb; list, now) == 0
        again = Dict(p.id => p for p in watched(wkb))
        @test again["2610.00002"].area == "Engineering" && again["2610.00003"].area == "Corals"
        @test all(p -> ismissing(p.relevance) && p.reason == "", values(again))
        @test again["2610.00003"].score == round((again["2610.00003"].area_score + first(again["2610.00003"].nearest).score) / 2; digits = 4)
        # One that recorded no basis takes its papers as judged for the group as it is.
        K.execute!(kb, "UPDATE watch SET relevance = 1")
        K.execute!(kb, "DELETE FROM kv WHERE key = 'watch_basis'")
        @test K.replace_watched!(bare) == 0 && K.watch_regrouped!(bare) === nothing
        @test all(p -> p.relevance == 1 && p.area !== missing, watched(bare))
        @test K.scalar(kb, "SELECT value FROM kv WHERE key = 'watch_basis'") == K.watch_basis(bare.config)
        # Recorded before a change to the group (as the Configuration page saves one), the change is seen.
        K.execute!(kb, "DELETE FROM kv WHERE key = 'watch_basis'")
        K.note_watch_basis!(bare); K.note_watch_basis!(wkb)               # the first recorded stands
        @test K.replace_watched!(wkb) == length(watched(wkb)) && all(p -> ismissing(p.relevance), watched(wkb))
        # The papers read in full have a map of their own: only they are placed on it, and near each other.
        firsts = sort(collect(keys(topic_of)))[1:4]
        for id in firsts
            K.store_parse!(kb, id, K.ParsedPaper(1, [K.Piece(:heading, 1, (0.0, 0.0, 0.0, 0.0), "Methods", 1, 1, "")],
                                                 [K.Section(1, 1, "", "Methods", "Methods", 1, 1)]))
        end
        @test K.explore_stale(kb)
        views = K.explore_map!(kb).data["views"]
        fully = Set(String(r.id) for r in K.query(kb, "SELECT doc_id AS id FROM papers p WHERE EXISTS (SELECT 1 FROM parses s WHERE s.paper_id = p.id)"))
        placed = Set(keys(views["read"]["docs"]))
        @test issubset(firsts, placed) && placed == intersect(fully, keys(views["all"]["docs"])) && length(placed) < length(views["all"]["docs"])
        @test all(n[1] in placed for d in values(views["read"]["docs"]) for n in d["near"])
        # A subset mapped by itself: one of the full map's clusters, laid out and clustered alone.
        least = K.SUBSET_LEAST[]
        try
            K.SUBSET_LEAST[] = 4
            me = K.local_caller(kb)
            whole = views["all"]
            cl = first(whole["clusters"])
            members = sort([id for (id, d) in whole["docs"] if d["c"] == cl["id"]])
            s = K.explore_set(kb, me, "cluster:$(cl["id"])"; abstracts = true)
            @test s.ids == members && s.name == cl["name"]
            g = K.explore_set_graph(kb, me, s.spec; abstracts = true)
            @test isempty(g["nodes"]) && g["job"] !== nothing && g["set"]["count"] == length(members) && !g["set"]["few"]
            job = K.JOBS[g["job"]]
            wait(job.done)
            @test job.status == :done && job.share !== nothing && 0.5 < job.share <= 1          # how far it had come, step by step
            g = K.explore_set_graph(kb, me, s.spec; abstracts = true)
            @test g["job"] === nothing && Set(n["id"] for n in g["nodes"]) == Set(members) && g["set"]["name"] == cl["name"]
            # One topic with nothing within it to tell apart: one cluster, as it is.
            @test all(n -> length(n["x"]) == 2 && length(n["px"]) == 2 && length(n["pp"]) == 3, g["nodes"]) && length(g["clusters"]) >= 1
            inner = first(g["clusters"])
            # A level further in: a cluster of a subset's own map, found in that map once it is made. A drift
            # across two topics is mapped as two clusters, and either holds some of its documents.
            other = first(id for (id, d) in whole["docs"] if d["c"] != cl["id"])
            two = K.explore_set(kb, me, "docs:$(members[1]),$other"; abstracts = true)
            wait(K.JOBS[K.explore_set_graph(kb, me, two.spec; abstracts = true)["job"]].done)
            g2 = K.explore_set_graph(kb, me, two.spec; abstracts = true)
            @test length(g2["clusters"]) >= 2
            deeper = K.explore_set(kb, me, "cluster:$(first(g2["clusters"])["id"])@$(two.spec)"; abstracts = true)
            @test deeper.needs === nothing && !isempty(deeper.ids) && issubset(deeper.ids, two.ids) && length(deeper.ids) < length(two.ids)
            @test deeper.trail == [Dict("spec" => two.spec, "name" => two.name)] && deeper.name == first(g2["clusters"])["name"]
            # Made again once the documents' vectors or titles change.
            @test K.cached_subset(kb, members) !== nothing
            K.execute!(kb, "UPDATE papers SET title = 'A coral study, retitled' WHERE doc_id = ?", (members[1],))
            K.explore_map!(kb)
            @test K.cached_subset(kb, members) === nothing
            # Until the subset's map is made again, a cluster of it waits on it.
            @test K.explore_set(kb, me, "cluster:$(inner["id"])@$(s.spec)"; abstracts = true).needs == K.explore_set(kb, me, s.spec; abstracts = true).ids
            # A drift's documents with the nearest of each; a search's first; what one may not see left out.
            d = K.explore_set(kb, me, "docs:$(members[1])")
            @test members[1] in d.ids && length(d.ids) == 1 + K.SUBSET_DRIFT_NEAR
            q = K.explore_set(kb, me, "q:kelp"; n = 4)
            @test length(q.ids) == 4 && all(id -> topic_of[id] == "kelp", q.ids) && q.name == "“kelp”"
            K.execute!(kb, "UPDATE papers SET access = 'private' WHERE doc_id = ?", (members[2],))
            uid = Int(K.scalar(kb, "INSERT INTO users (email, name, created_at) VALUES ('ada@x.org', 'Ada', ?) RETURNING id", (K.now_iso(),)))
            ada = K.Caller(uid, "Ada", "ada@x.org", Set(["read", "library", "tasks.view"]), :session, nothing)
            @test !(members[2] in K.explore_set(kb, ada, "cluster:$(cl["id"])"; abstracts = true).ids)
            # Too few to lay out, or no such subset.
            K.SUBSET_LEAST[] = 50
            few = K.explore_set_graph(kb, me, s.spec; abstracts = true)
            @test few["set"]["few"] && isempty(few["nodes"]) && few["job"] === nothing
            @test_throws ErrorException K.explore_set(kb, me, "cluster:999")
            @test_throws ErrorException K.explore_set(kb, me, "shelf:1")
            @test_throws ErrorException K.explore_set(kb, ada, "project:NONE")
        finally
            K.SUBSET_LEAST[] = least
        end
        close(kb); close(con)
    finally
        restore_qdrant!(saved)
        close(qdrant); close(service)
    end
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

@zset "a project's map: its threads, where each stands, and what waits" begin
    kb = open_kb(temp_config(layers = Layer[]))
    me, bot = K.person("Rowan"), K.agent("Claude for Rowan")
    (; Date, Day, DateTime) = K.Dates
    K.create_project!(kb, "Edge"; key = "ED", by = me)
    K.create_milestone!(kb, "ED", "Paper"; due = "2026-11-15")
    add_papers!(kb, ["2609.00001"])
    settling = K.create_task!(kb, "ED", "Settlement rates"; milestone = "Paper", status = "in_progress", by = me)
    found = K.create_task!(kb, "ED", "Count the recruits"; parent = settling, status = "done", by = me)
    expand = K.create_task!(kb, "ED", "Expand the settlement model"; parent = settling, status = "ready", by = me)
    figures = K.create_task!(kb, "ED", "Figures"; status = "review", by = me)
    K.decline_task!(kb, K.create_task!(kb, "ED", "Dropped"; status = "proposed", by = bot); by = me)
    K.note_task!(kb, found, "Cycles to period 16."; kind = "progress", by = bot)
    K.note_task!(kb, figures, "Which colour map?"; kind = "question", by = bot)
    K.link_task!(kb, settling, "paper", "2609.00001"; by = me)
    f = K.create_finding!(kb, "ED", "The model matches the counts"; evidence = [(; kind = "task", target = found)], by = bot)
    # Read as the service sends it: every task but the declined, with what they rest on and link to.
    m = K.read_project_map(K.JSON.parse(K.JSON.json(K.project_map(kb, "ed"))))
    @test sort(collect(keys(m.tasks))) == sort([settling, found, expand, figures]) && m.tasks[found].parent == settling
    @test only(m.findings).ref == f && only(m.findings).tasks == [found]
    @test (settling, "paper", "2609.00001") in [(l.task, l.kind, l.target) for l in m.links]
    @test only(m.milestones).due == Date(2026, 11, 15) && only(m.milestones).start == Date(m.generated)
    # Threads: a milestone's tasks, then each task in none; or named by hand, the rest under Other.
    ts = K.threads(m)
    @test [(t.name, t.roots) for t in ts] == [("Paper", [settling]), ("No milestone", [figures])]
    @test [(t.name, t.roots) for t in K.threads(m; groups = ["Settling" => [lowercase(settling)]])] == [("Settling", [settling]), ("Other", [figures])]
    # A task in another milestone than the one above it goes to its own milestone's thread.
    K.create_milestone!(kb, "ED", "Week")
    K.update_task!(kb, expand; milestone = "Week", by = me)
    moved = K.read_project_map(kb, "ED")
    @test [(t.name, t.tasks) for t in K.threads(moved)] == [("Paper", [settling, found]), ("Week", [expand]), ("No milestone", [figures])]
    K.update_task!(kb, expand; milestone = "Paper", by = me)
    # A subtask named on its own is its thread's, and leaves the thread above it.
    @test [(t.name, t.tasks) for t in K.threads(m; groups = ["Settling" => [settling], "Escape" => [expand]])] ==
          [("Settling", [settling, found]), ("Escape", [expand]), ("Other", [figures])]
    s = K.thread_state(m, ts[1])
    @test (s.state, s.done, s.total, [x.ref for x in s.next]) == ("active", 1, 3, [settling, expand])
    s = K.thread_state(m, ts[2])
    @test [x.ref for x in s.review] == [figures] && only(s.asked).text == "Which colour map?"
    @test K.thread_state(m, ts[1]; now = m.generated + Day(20)).state == "dormant"
    @test sum(values(K.activity_by_day(m, ts[1]))) == 4                 # three made and a note
    # Planning is not work: a move between the planning columns leaves a thread as it was.
    K.update_task!(kb, expand; status = "backlog", priority = 1, by = me)
    later = K.read_project_map(kb, "ED")
    @test sum(values(K.activity_by_day(later, K.threads(later)[1]))) == 4
    table = K.glance_markdown(m, ts)
    @test occursin("| Paper | active | 1/3 |", table) && occursin("| No milestone | active | 0/1 |", table) && occursin("1 in Review, 1 question |", table)
    text = K.summary_markdown(m, ts)
    @test occursin("2 threads, 2 still open", text) && occursin("1 finding drafted: $f.", text) && occursin("Due next: Paper (15 Nov).", text)
    @test occursin("Waiting on a person: 1 in Review, 1 question from agents.", text)
    # What is finished: a done task whose parent is not, with what is under it and when it was done.
    done = only(K.finished(m))
    @test (done.ref, done.subtasks, done.commits) == (found, 0, 0) && done.at == K.done_at(m, found)
    @test occursin("**$found** Count the recruits · done", K.finished_markdown(m)) && occursin("**$f** (draft,", K.finished_markdown(m))
    # Its codebase as read: each file's size, definitions and summary.
    root = mktempdir()
    write(joinpath(root, "edge.jl"), "\"Trace a line.\"\nfunction trace(x)\n    x\nend\n\nstep(x) = x + 1\n")
    mkpath(joinpath(root, "notebooks"))
    write(joinpath(root, "notebooks", "scan.jl"), "#%% code id=run\ny = trace(1)\n")
    write(joinpath(root, "notebooks", "other.jl"), "#%% code id=run\nz = 2\n")
    code = K.add_codebase!(kb, root; name = "edge")
    K.parse_code!(kb, code)
    K.project_codebase!(kb, "ED", code; by = me)
    withcode = K.read_project_map(K.JSON.parse(K.JSON.json(K.project_map(kb, "ED"))))
    @test [(f.path, f.definitions, f.work, f.used_by) for f in withcode.code] == [("edge.jl", 2, Dict{String,Int}(), ["notebooks/scan.jl"])]
    @test only(withcode.code).lines > 0
    # Its notebooks, with the files whose definitions they call and the tasks that link to them.
    K.link_task!(kb, settling, "notebook", "notebooks/scan.jl"; by = me)
    nbs = K.read_project_map(K.JSON.parse(K.JSON.json(K.project_map(kb, "ED")))).notebooks
    @test sort([(n.path, n.uses, n.tasks) for n in nbs]) == [("notebooks/other.jl", String[], String[]), ("notebooks/scan.jl", ["edge.jl"], [settling])]
    # Times from git carry an offset.
    @test K.parse_iso("2026-10-05T12:00:00-07:00") == DateTime(2026, 10, 5, 19) && K.parse_iso("2026-10-05T12:00:00Z") == DateTime(2026, 10, 5, 12)
    @test K.parse_iso("2026-10-05T12:00:00+0530") == DateTime(2026, 10, 5, 6, 30) && K.parse_iso("2026-10-05T12:00:00.250Z") == DateTime(2026, 10, 5, 12)
    @test_throws "Not an ISO 8601 time" K.parse_iso("yesterday")
    @test K.iso(DateTime(2026, 10, 5, 12, 0, 9)) == "2026-10-05T12:00:09Z" && K.iso(0.9) == "1970-01-01T00:00:00Z"
    close(kb)
end

@zset "a project's library" begin
    kb = open_kb(temp_config(layers = Layer[]))
    me, bot = K.person("Rowan"), K.agent("Claude for Rowan")
    K.create_project!(kb, "Edge"; key = "ED", by = me)
    add_papers!(kb, ["2609.00001", "2609.00002"])
    # A person's item is kept, with why it matters; an agent's is proposed until a person keeps it.
    a = K.library_add!(kb, "ED", "@arXiv:2609.00001"; why = "The scan's method.", by = me)
    b = K.library_add!(kb, "ED", "2609.00002"; why = "A rival result.", by = bot)
    @test [(x.target, x.status) for x in K.library(kb, "ED")] == [("2609.00001", "kept"), ("2609.00002", "proposed")]
    @test_throws "Only a person" K.library_keep!(kb, "ED", b; by = bot)
    @test_throws "No paper" K.library_add!(kb, "ED", "2609.99999"; by = me)
    @test_throws "A library holds" K.library_add!(kb, "ED", "@ED-1"; by = me)
    @test K.library_add!(kb, "ED", "2609.00001"; why = "Its method.", by = me) == a && first(K.library(kb, "ED")).why == "Its method."
    K.library_keep!(kb, "ED", b; by = me)
    @test all(x -> x.status == "kept", K.library(kb, "ED")) && K.library_papers(kb, "ED") == Set(["2609.00001", "2609.00002"])
    @test_throws "only what an agent proposed" K.library_remove!(kb, "ED", a; by = bot)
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
    @test K.library_holding(kb, "paper", "2609.00002") == Dict("ED" => (; id = b, status = "kept", why = "A rival result."),
                                                              "WA" => (; id = b + 1, status = "proposed", why = ""))
    @test K.library_holding(kb, "codebase", code)["ED"].id == 0
    # Searching within it.
    @test [h.doc_id for h in K.search(kb, "2609.00002 2609.00001"; only = Set(["2609.00001"]))] == ["2609.00001"]
    K.library_remove!(kb, "ED", b; by = me)
    @test K.library_papers(kb, "ED") == Set(["2609.00001"])
    close(kb)
end

@zset "searching for the tasks a person took part in" begin
    kb = open_kb(temp_config(layers = Layer[]))
    K.add_test_account!(kb, "Benedikt Okafor"; roles = String[])
    ada_id = K.add_test_account!(kb, "Ada Byron"; roles = String[])
    ben, ada = K.person("Benedikt Okafor"), K.person("Ada Byron")
    K.create_project!(kb, "Edge"; key = "ED", owner = ada_id, by = ada)
    made = K.create_task!(kb, "ED", "Trace the currents"; by = ben)
    noted = K.create_task!(kb, "ED", "Map the spawning sites"; by = ada)
    K.note_task!(kb, noted, "The reef model is too coarse"; by = ben)
    moved = K.create_task!(kb, "ED", "Fit the growth curves"; by = ada)
    K.update_task!(kb, moved; status = "ready", by = K.agent("Claude for Benedikt Okafor"))         # their agent, for them
    given = K.create_task!(kb, "ED", "Check the reef"; by = ada)
    K.set_member!(kb, "ED", "benedikt-okafor@example.test", "contributor"; by = "ada-byron@example.test")
    K.update_task!(kb, given; assignee = "benedikt-okafor@example.test", by = ada)
    named = K.create_task!(kb, "ED", "Ask Benedikt about the reef"; by = ada)
    K.link_task!(kb, named, "person", "benedikt-okafor@example.test"; by = ada)                 # names him
    K.create_task!(kb, "ED", "Unrelated"; by = ada)
    nomeaning = (kb, t) -> Tuple{Int,String}[]
    refs(q) = Set(h.ref for h in K.search_tasks(kb, q; meaning = nomeaning))
    his = Set([made, noted, moved, given, named])
    # A name alone, its beginnings, or one letter off; a filter; a reference as the board writes it.
    @test refs("Benedict") == refs("Ben Ok") == refs("person:Benedikt") == his
    @test refs("@[Benedikt Okafor](person:benedikt-okafor@example.test)") == his
    @test refs("person:benedikt-okafor@example.test reef") == Set([noted, given, named])
    @test isempty(refs("person:Nobody")) && refs("curves") == Set([moved])
    # Each shows what the person did.
    did(ref) = only(h for h in K.search_tasks(kb, "Benedict"; meaning = nomeaning) if h.ref == ref).matches[1]
    @test did(noted).field == "person" && did(noted).snippet == "wrote: The reef model is too coarse" && did(noted).event > 0
    @test startswith(did(moved).snippet, "moved it from") && did(moved).who == "Claude for Benedikt Okafor"
    @test did(given).snippet == "assigned to it" && did(made).snippet == "created it" && did(named).snippet == "named in it"
    close(kb)
end

@zset "matching text to the tasks it is about" begin
    @test K.match_line((; field = "note", who = "Ada", kind = "comment", at = "2026-10-04T13:49:17Z", snippet = "the \x01reef\x02\nsurvey")) ==
          "Ada (comment, 2026-10-04): the **reef** survey"
    @test K.match_line((; field = "title", who = "", kind = "", at = "", snippet = "x")) == "title: x"
    kb = open_kb(temp_config(layers = Layer[]))
    me = K.person("Rowan")
    K.create_project!(kb, "Match"; key = "MT", by = me)
    build = K.create_task!(kb, "MT", "Speed up the site build"; by = me)
    K.note_task!(kb, build, "Cached the pages keyed by a hash in figure_cuts, so unchanged ones are kept"; kind = "progress", by = me)
    K.execute!(kb, "UPDATE tasks SET archived_at = '2026-10-01' WHERE id = ?", (K.task_id_or_nothing(kb, build),))   # finished and archived
    phone = K.create_task!(kb, "MT", "Add a gallery for the hydrophone images"; by = me)
    transect = K.create_task!(kb, "MT", "Add a gallery for the transect drawings"; by = me)
    gone = K.create_task!(kb, "MT", "Hydrophone gallery, as first asked"; by = me)
    K.execute!(kb, "UPDATE tasks SET declined_at = '2026-10-02' WHERE id = ?", (K.task_id_or_nothing(kb, gone),))
    for i in 1:30
        K.create_task!(kb, "MT", "Other work number $i on the site and its pages"; by = me)
    end
    refs(m) = [t.ref for t in m.tasks]
    @test K.match_terms("Where is the hydrophone gallery, and what did QC do in 3D?") == ["hydrophone", "gallery", "qc", "3d"]
    # A sentence naming an identifier finds the archived task whose note alone names it, by words alone.
    one = only(K.match_tasks(kb, [(; id = "a", text = "We should reuse the figure_cuts hash when a build makes the pages again")]))
    @test one.id == "a" && build in first(refs(one), 3)
    hit = only(t for t in one.tasks if t.ref == build)
    @test hit.archived && any(x -> x.field == "note" && x.kind == "progress" && occursin("\x01figure\x02", x.snippet), hit.matches)
    @test !(build in refs(only(K.match_tasks(kb, [(; id = "a", text = "the figure_cuts hash")]; archived = false))))
    # The task naming the subject ranks above one of the same kind; a declined one never shows.
    two = only(K.match_tasks(kb, [(; id = "b", text = "Where is the gallery for the hydrophone images going?")]))
    @test first(refs(two)) == phone && findfirst(==(transect), refs(two)) > 1 && !(gone in refs(two))
    @test !(phone in refs(only(K.match_tasks(kb, [(; id = "b", text = "hydrophone gallery")]; visible = r -> r != phone))))
    @test isempty(only(K.match_tasks(kb, [(; id = "c", text = "the and of it")])).tasks)
    # Many at once, by words alone, quickly; with meaning, every text embedded in one request.
    items = [(; id = string(i), text = "The hydrophone gallery and the transect drawings, item $i") for i in 1:25]
    t = @elapsed out = K.match_tasks(kb, items)
    @test length(out) == 25 && all(m -> !isempty(m.tasks), out) && t < 5
    asked = Ref(0)
    rankings(kb, texts) = (asked[] += 1; [[(K.task_id_or_nothing(kb, transect), "t:$(K.task_id_or_nothing(kb, transect))")] for _ in texts])
    fused = K.match_tasks(kb, items[1:3]; meaning = true, rankings)
    @test asked[] == 1 && all(m -> transect in refs(m), fused)
    # Where several tasks stand, in one call.
    st = K.task_statuses(kb, [build, phone, "MT-999"])
    @test [x.ref for x in st] == [build, phone] && st[1].archived && !isempty(st[1].last_note_at) && st[2].last_note_at == ""
    close(kb)
end

@zset "a task or project asked for twice" begin
    kb = open_kb(temp_config())
    me, ada = K.person("Rowan"), K.person("Ada")
    @test K.create_project!(kb, "Twice"; key = "TW", by = me) == "TW"
    @test K.create_project!(kb, "Twice"; key = "tw", by = me) == "TW"                    # the same, moments later: that one
    @test_throws "already" K.create_project!(kb, "Other"; key = "TW", by = me)
    @test_throws "already" K.create_project!(kb, "Twice"; key = "TW", by = ada)
    made = K.create_task!(kb, "TW", "Write it"; subtasks = ["One"], by = me)
    @test K.create_task!(kb, "TW", "Write it"; subtasks = ["One"], by = me) == made
    @test K.scalar(kb, "SELECT count(*) FROM tasks") == 2                                 # the task and its subtask, once
    @test K.create_task!(kb, "TW", "Write it"; by = ada) != made                         # someone else's
    @test K.create_task!(kb, "TW", "Write it"; body = "More", by = me) != made           # another task
    @test K.create_task!(kb, "TW", "One"; parent = made, by = me) == "TW-2"              # the plan's subtask, asked for again
    # Asked for again later, it is another task.
    K.execute!(kb, "UPDATE tasks SET created_at = '2020-01-01T00:00:00Z'")
    @test K.create_task!(kb, "TW", "Write it"; by = me) != made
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

@zset "embedding a batch that outlasts the timeout" begin
    # Ollama taking too long over a batch: it is embedded in halves, down to what answers in time, and
    # the batches after it start at that size.
    port, sizes = 17000 + rand(0:999), Int[]
    server = K.HTTP.serve!("127.0.0.1", port) do req
        n = length(K.JSON.parse(String(req.body))["input"])
        push!(sizes, n)
        n > 2 && sleep(8)
        K.HTTP.Response(200, K.JSON.json(Dict("embeddings" => [[Float32(n), 1f0] for _ in 1:n])))
    end
    try
        vecs = K.ollama_embed(temp_config(; ollama_url = "http://127.0.0.1:$port"), "m", ["t$i" for i in 1:6]; timeout = 3, size = Ref(4))
        @test length(vecs) == 6 && all(v -> v[1] <= 2, vecs)
        @test sizes == [4, 2, 2, 2]                                     # the batches after it start at the size that answered
    finally
        close(server)
    end
end

@zset "a search's query embedded ahead of bulk batches" begin
    # A bulk embedding holds back its next batch while a search waits on Ollama, and fits its batches
    # to about BATCH_SECONDS of work.
    port, sent = 17000 + rand(0:999), String[]
    server = K.HTTP.serve!("127.0.0.1", port) do req
        input = K.JSON.parse(String(req.body))["input"]
        push!(sent, startswith(first(input), "q") ? "query" : "batch of $(length(input))")
        startswith(first(input), "q") && sleep(1)
        K.HTTP.Response(200, K.JSON.json(Dict("embeddings" => [[1f0, 0f0] for _ in input])))
    end
    try
        c, l = temp_config(; ollama_url = "http://127.0.0.1:$port"), K.Layer(; name = "t", model = "m", unit = :chunk)
        q = Threads.@spawn K.embed(c, l, ["q one"]; query = true)
        while isempty(sent)
            sleep(0.01)
        end
        size = Ref(4)
        vecs = K.embed(c, l, ["t$i" for i in 1:40]; size)
        wait(q)
        @test length(vecs) == 40 && first(sent) == "query" && sent[2] == "batch of 4"
        @test size[] == K.EMBED_BATCH                                   # quick batches grow to the largest
    finally
        close(server)
    end
end

@zset "a search embeds its query once for the layers of one model" begin
    qdrant, colls, qport = standin_qdrant()
    saved = qdrant_state()
    port, bodies = 17000 + rand(0:999), Any[]
    server = K.HTTP.serve!("127.0.0.1", port) do req
        body = K.JSON.parse(String(req.body))
        push!(bodies, body)
        K.HTTP.Response(200, K.JSON.json(Dict("embeddings" => [[1f0, 0f0] for _ in body["input"]])))
    end
    try
        K.Qdrant.use!("http://127.0.0.1:$qport")
        layers = [K.Layer(; name = "chunks", model = "m", unit = :chunk, query_prefix = "Q: "),
                  K.Layer(; name = "sections", model = "m", unit = :section, query_prefix = "Q: "),
                  K.Layer(; name = "other", model = "n", unit = :chunk)]
        kb = open_kb(temp_config(; ollama_url = "http://127.0.0.1:$port", qdrant_url = "http://127.0.0.1:$qport", layers, ollama_keep_alive = "2h"))
        foreach(l -> K.ensure_layer!(kb, l, 2), layers)
        @test length(colls) == 3                                 # on the stand-in, not a Qdrant this machine runs
        q = "reef crest $(rand(UInt32))"                         # not in the cache of query vectors
        @test [first(r) for r in K.rankings(kb, q)] == ["keyword", "chunks", "sections", "other"]
        @test sort([(b["model"], only(b["input"])) for b in bodies]) == [("m", "Q: $q"), ("n", q)]
        @test all(b -> b["keep_alive"] == "2h", bodies)
        close(kb)
    finally
        close(server)
        restore_qdrant!(saved)
        close(qdrant)
    end
end

@zset "summarizer configuration" begin
    path = tempname() * ".toml"
    write(path, """
        summarizer = "opus-agent-pdf"
        judge = "local-judge"

        [[summarizers]]
        name = "local-judge"
        kind = "agent"
        model = "ollama:qwen3:32b"
        reads = "text"
        """)
    c = K.validate(K.load_config(path))
    @test c.summarizer == "opus-agent-pdf" && c.code_summarizer == "deepseek-v4.1-flash"
    @test K.summarizer(c, "local-judge").kind == :agent && K.summarizer(c, "local-judge").reads == :text
    @test K.summarizer(c, "deepseek-flash").kind == :api                   # the defaults stay alongside
    summary_layers = [l for l in c.layers if !isempty(l.source) && !l.trial]
    @test all(l -> l.source == "opus-agent-pdf", summary_layers)
    # A codebase's summaries come from the code summarizer.
    @test K.summarizer_for(c, first(summary_layers), "code-demo").name == "deepseek-v4.1-flash"
    @test K.summarizer_for(c, first(summary_layers), "2609.00001").name == "opus-agent-pdf"
    @test K.validate(Config(; code_summarizer = "opus-agent-code")) isa Config          # agents summarize code too
    @test_throws ErrorException K.validate(Config(; judge = "nobody"))
    # Layers of summaries are named for whose summaries they embed: the summarizer's model.
    l = first(summary_layers)
    @test occursin(r"^(paper|section) summaries by opus · ", K.ranking_label(c, l.name))
    @test K.ranking_label(c, "keyword") == "keyword"
end

@zset "agent summarizer" begin
    # A stand-in for Kaimon's agent tools that plays the agent: asked to follow BRIEF.md, it writes a
    # summary for every section task.md lists; asked anything else, it answers from its working directory.
    opened = Dict{String,String}()
    replies = Dict{String,String}()
    sent = String[]
    usage = Dict("inputTokens" => 37, "outputTokens" => 11, "cacheReadTokens" => 2100, "cacheCreationTokens" => 380)
    skip_file = Ref(false)         # the next code batch leaves out a file
    fake(name, args) = if name == :agent_open
        opened[args["id"]] = args["cwd"]
        # Summarizers only read and write files, in their own folder; the tutor also searches the
        # knowledge base. What they are linked to (a PDF, a codebase) they may read too. An ACP agent is
        # held to them by Kaimon's specialist preset, its file tools named as it names them.
        acp = K.acp_model(args["model"])
        files = acp ? K.ACP_FILE_TOOLS : K.file_tools(args["cwd"])
        @test args["allowed_tools"] == (startswith(args["id"], "zemi-chat-") ? [files; K.tutor_tools()] : files) &&
              args["permission"] == (acp ? "specialist" : "default") && get(args, "only", false) === !acp   # those tools and no others
        acp || @test all(t -> endswith(t, "(/" * realpath(args["cwd"]) * "/**)"), files)
        @test args["confine_allow"] == K.agent_reads(args["cwd"])
        isdir(joinpath(args["cwd"], "repo")) && @test realpath(joinpath(args["cwd"], "repo")) in args["confine_allow"]
        startswith(args["id"], "zemi-chat-") && @test args["effort"] == "medium"     # quick turns, to converse
        K.JSON.json(Dict("agent_id" => args["id"]))
    elseif name == :agent_send
        push!(sent, args["text"])
        dir = opened[args["agent_id"]]
        if occursin("BRIEF-files.md", args["text"])
            task = only(m[1] for m in eachmatch(r"(files-[\w-]+)\.md", args["text"]))
            ords = [m[1] for m in eachmatch(r"^- (\d+):"m, read(joinpath(dir, "$task.md"), String))]
            @test isdir(joinpath(dir, "repo"))
            skip_file[] && !endswith(task, "-again") && (skip_file[] = false; pop!(ords))     # an agent passing over a file
            write(joinpath(dir, "$task.json"), K.JSON.json(Dict(o => "File $o." for o in ords)))
            replies[args["agent_id"]] = "Written."
        elseif occursin("BRIEF-tree.md", args["text"])
            ords = [m[1] for m in eachmatch(r"^- (\d+):"m, read(joinpath(dir, "tree.md"), String))]
            write(joinpath(dir, "tree.json"), K.JSON.json(Dict("dirs" => Dict(o => "Directory $o." for o in ords),
                                                                "codebase" => "A demo.\nTopics: demo")))
            replies[args["agent_id"]] = "Written."
        elseif occursin("BRIEF-part.md", args["text"])
            task = only(m[1] for m in eachmatch(r"(part-\d+)\.md", args["text"]))
            ords = [m[1] for m in eachmatch(r"^- (\d+):"m, read(joinpath(dir, "$task.md"), String))]
            @test all(o -> occursin("=== $o: ", read(joinpath(dir, "$task.txt"), String)), ords)
            write(joinpath(dir, "$task.json"), K.JSON.json(Dict(o => "Part section $o." for o in ords)))
            replies[args["agent_id"]] = "Written."
        elseif occursin("BRIEF-whole.md", args["text"])
            @test occursin("Part section 1.", read(joinpath(dir, "whole.md"), String))
            write(joinpath(dir, "whole.json"), K.JSON.json(Dict("paper" => "The document.\nTopics: x")))
            replies[args["agent_id"]] = "Written."
        elseif occursin("BRIEF.md", args["text"])
            ords = [m[1] for m in eachmatch(r"^- (\d+):"m, read(joinpath(dir, "task.md"), String))]
            @test occursin("First words", read(joinpath(dir, "paper.txt"), String))
            write(joinpath(dir, "summaries.json"), K.JSON.json(Dict(
                "sections" => Dict(o => "Section $o, read whole." for o in ords), "paper" => "The paper.\nTopics: a, b")))
            replies[args["agent_id"]] = "Written."
        else
            replies[args["agent_id"]] = "Seen: " * join(sort(readdir(dir)), ", ")
        end
        K.JSON.json(Dict("turn" => 1))
    elseif name == :agent_status
        K.JSON.json(Dict("status" => haskey(opened, args["agent_id"]) ? "idle" : "dead"))
    elseif name == :agent_output
        K.JSON.json(Dict("done" => true, "status" => "idle", "text" => replies[args["agent_id"]],
                         "usage" => usage))
    else
        "{}"
    end
    saved = K.AGENT_CALL[]
    K.AGENT_CALL[] = fake
    try withenv("XDG_CACHE_HOME" => mktempdir()) do
        s = Summarizer(; name = "agent-t", kind = :agent, model = "opus", reads = :text)
        api = Summarizer(; name = "api-t", url = "http://127.0.0.1:1", model = "m")
        kb = open_kb(temp_config(layers = Layer[], summarizers = [s, api], summarizer = "agent-t", code_summarizer = "api-t", judge = "agent-t"))
        add_papers!(kb, ["2609.00001"])
        piece(kind, text, sec) = K.Piece(kind, 1, (0.0, 0.0, 0.0, 0.0), text, sec, kind == :heading ? 1 : 0, "")
        sections = [K.Section(1, 1, "1", "1. One", "1. One", 1, 1), K.Section(2, 1, "2", "2. Two", "2. Two", 1, 1)]
        K.store_parse!(kb, "2609.00001", K.ParsedPaper(1, [piece(:heading, "1. One", 1), piece(:paragraph, repeat("First words. ", 30), 1),
                                                          piece(:heading, "2. Two", 2), piece(:paragraph, repeat("Second words. ", 30), 2)], sections))
        function total(summary, doc)
            rs = summaries(kb, doc; summarizer = summary.name)
            return map(k -> sum(skipmissing(getproperty(r, k) for r in rs)),
                       (:input_tokens, :output_tokens, :cache_read_tokens, :cache_creation_tokens))
        end
        @test summarize_paper!(kb, s, "2609.00001") == 3                  # two sections and the paper
        @test total(s, "2609.00001") == (37, 11, 2100, 380)
        @test [x.text for x in summaries(kb, "2609.00001"; summarizer = "agent-t")] ==
              ["The paper.\nTopics: a, b", "Section 1, read whole.", "Section 2, read whole."]
        source = K.paper_json(K.site_paper(kb, "2609.00001"; related = false))["provenance"]
        @test source.model == "opus" && source.summarizer == s.name && source.read_mode == "text"
        @test source.prompt_version == K.prompt_version(s) && !isempty(source.input_sha) && !isempty(source.created_at)
        n = length(opened)
        @test summarize_paper!(kb, s, "2609.00001") == 0 && length(opened) == n   # current: no agent opened
        # A paper summary from an older brief is out of date even when every section summary is current.
        K.execute!(kb, "UPDATE summaries SET input_sha = 'older' WHERE unit_key = 'p:2609.00001'")
        @test summarize_paper!(kb, s, "2609.00001") == 3 && length(opened) == n + 1
        # Whether reading the paper again would replace the agent's summaries, which sync limits.
        same = open_kb(Config(; data_dir = kb.config.data_dir, collection_prefix = "zemi_test", summarizers = [s, api],
                              summarizer = "agent-t", code_summarizer = "api-t", judge = "agent-t",
                              layers = [Layer(; name = "paper-summary-t", model = "m", unit = :paper, source = "agent-t")]))
        @test K.agent_summaries(kb, s, "2609.00001") == :current && !K.resummarizes(same, "2609.00001")
        @test K.resummarizes(same, "2609.00001"; newer = true)                  # a newer version is read whole again
        add_papers!(kb, ["2609.00002"])
        @test K.agent_summaries(kb, s, "2609.00002") == :none && !K.resummarizes(same, "2609.00002"; newer = true)
        K.execute!(kb, "UPDATE summaries SET input_sha = 'older' WHERE unit_key = 's:2609.00001:1'")
        @test K.agent_summaries(kb, s, "2609.00001") == :stale && K.resummarizes(same, "2609.00001")
        close(same)
        # A long document: only the out-of-date section is read again, in its batch, then the whole.
        n = length(opened)
        @test K.agent_summarize_long!(kb, s, "2609.00001", K.section_texts(kb, "2609.00001"); batch_chars = 10) == 2
        @test length(opened) == n + 2 && K.agent_summaries(kb, s, "2609.00001") == :current
        @test total(s, "2609.00001") == (74, 22, 4200, 760)
        @test [x.text for x in summaries(kb, "2609.00001"; summarizer = "agent-t")] ==
              ["The document.\nTopics: x", "Part section 1.", "Section 2, read whole."]
        # An agent that sees images but not a PDF is given the paper's figures, as cut from it, with their captions.
        codex = Summarizer(; name = "codex-t", kind = :agent, model = "acp:codex", reads = :figures)
        write(joinpath(mkpath(K.figures_dir(kb.config, "2609.00001")), "fig-1.webp"), "image")
        p1 = K.paper_id(kb, "2609.00001")
        K.execute!(kb, """INSERT INTO figures (paper_id, kind, number, label, caption, file) VALUES
                          (?, 'figure', 1, 'Figure 1', 'Figure 1: A flow.', 'fig-1.webp'), (?, 'table', 2, 'Table 2', 'Lost.', 'table-2.webp')""", (p1, p1))
        @test summarize_paper!(kb, codex, "2609.00001") == 3
        given = K.agents_dir("codex-t", "2609.00001")
        @test readdir(joinpath(given, "figures")) == ["fig-1.webp"] && !islink(joinpath(given, "figures", "fig-1.webp"))
        @test read(joinpath(given, "figures.md"), String) == "- figures/fig-1.webp: Figure 1: A flow.\n"
        @test occursin("images in figures/", read(joinpath(given, "BRIEF.md"), String))
        # Asked for the text alone, it reads the text alone.
        @test summarize_paper!(kb, Summarizer(; name = "codex-text", kind = :agent, model = "acp:codex", reads = :text), "2609.00001") == 3
        @test !ispath(joinpath(K.agents_dir("codex-text", "2609.00001"), "figures")) &&
              !occursin("figures/", read(joinpath(K.agents_dir("codex-text", "2609.00001"), "BRIEF.md"), String))

        # An agent that reads the PDF is judged by the PDF and the section list: reading the same PDF
        # better leaves its summaries current, where a text reader's go out of date.
        pdf = Summarizer(; name = "agent-pdf", kind = :agent, model = "opus", reads = :pdf)
        pid = K.paper_id(kb, "2609.00001")
        K.execute!(kb, "UPDATE parses SET file_sha = 'pdf-1' WHERE paper_id = ?", (pid,))
        K.import_summaries!(kb, pdf, "2609.00001"; sections = Dict(1 => "One.", 2 => "Two."), paper = "Paper.\nTopics: a")
        @test K.agent_summaries(kb, pdf, "2609.00001") == :current
        # External imports have no usage report. A PDF worker reports one total for the whole paper.
        counts = only(r for r in K.contents_json(kb, [])["summaries"] if r["summarizer"] == pdf.name)
        @test counts["input"] === counts["output"] === counts["cache_read"] === counts["cache_creation"] === nothing
        source = joinpath(mktempdir(), "source.pdf")
        write(source, "%PDF-1.4")
        K.execute!(kb, "INSERT INTO files VALUES (?, ?, 'pdf-1', 8, ?)", (pid, source, K.now_iso()))
        K.execute!(kb, "DELETE FROM summaries WHERE summarizer = ?", (pdf.name,))
        @test summarize_paper!(kb, pdf, "2609.00001") == 3
        @test total(pdf, "2609.00001") == (37, 11, 2100, 380)
        @test summarize_paper!(kb, pdf, "2609.00001") == 0 && total(pdf, "2609.00001") == (37, 11, 2100, 380)
        @test occursin("Summaries by agent-pdf (opus): 3 for 1 paper(s), 37 input / 11 output tokens, 2100 cache read / 380 cache write tokens (reported only)", K.format_status(kb))
        counts = only(r for r in K.contents_json(kb, [])["summaries"] if r["summarizer"] == pdf.name)
        @test (counts["cache_read"], counts["cache_creation"]) == (2100, 380)
        K.execute!(kb, "UPDATE blocks SET text = text || ' Read better.' WHERE paper_id = ? AND kind = 'paragraph'", (pid,))
        @test K.agent_summaries(kb, pdf, "2609.00001") == :current && K.agent_summaries(kb, s, "2609.00001") == :stale
        K.execute!(kb, "UPDATE parses SET file_sha = 'pdf-2' WHERE paper_id = ?", (pid,))
        @test K.agent_summaries(kb, pdf, "2609.00001") == :stale                   # another PDF
        # Summaries judged by the text, as before, are judged by the PDF once the knowledge base opens.
        texts = K.section_texts(kb, "2609.00001")
        old(text) = K.summary_input_sha(pdf, text)
        K.execute!(kb, "UPDATE summaries SET input_sha = ? WHERE paper_id = ? AND summarizer = 'agent-pdf' AND unit_key = 'p:2609.00001'",
                   (old(K.paper_input(texts)), pid))
        for t in texts
            K.execute!(kb, "UPDATE summaries SET input_sha = ? WHERE paper_id = ? AND summarizer = 'agent-pdf' AND unit_key = ?",
                       (old(t.text), pid, "s:2609.00001:$(t.ord)"))
        end
        K.execute!(kb, "DELETE FROM kv WHERE key = 'pdf_summary_keys'")
        again = open_kb(Config(; data_dir = kb.config.data_dir, collection_prefix = "zemi_test", summarizers = [s, api, pdf],
                               summarizer = "agent-t", code_summarizer = "api-t", judge = "agent-t", layers = Layer[]))
        @test K.agent_summaries(again, pdf, "2609.00001") == :current && K.rekey_pdf_summaries!(again) == 0   # once
        close(again)
        K.execute!(kb, "UPDATE blocks SET text = replace(text, ' Read better.', '') WHERE paper_id = ?", (pid,))

        # A conversation with the tutor about a paper: its folder holds the paper and what is known of
        # it, the reply is written as it comes, and the conversation is kept and goes on.
        chat = K.ask_chat!(kb, "2609.00001", "What does it do?")
        for _ in 1:200
            last(K.chat_messages(kb, chat).messages).status == "thinking" || break
            sleep(0.05)
        end
        c = K.chat_messages(kb, chat)
        @test c.doing === nothing                                       # answered: nothing in progress
        @test [m.role for m in c.messages] == ["user", "tutor"] && last(c.messages).status == "done"
        @test occursin("context.md", last(c.messages).text) && occursin("paper.txt", last(c.messages).text)
        @test occursin("## Its sections, summarized", read(joinpath(K.agents_dir("chats", chat), "context.md"), String))
        @test only(K.chats(kb, "2609.00001")).title == "What does it do?"
        # What the tutor writes into files/ is served, and nothing else in or beyond its folder.
        files = joinpath(K.agents_dir("chats", chat), "files")
        write(joinpath(files, "plot.svg"), "<svg/>"); write(joinpath(files, "page.html"), "<p>hi</p>")
        @test K.chat_file(kb, chat, "plot.svg") == joinpath(files, "plot.svg")
        @test all(n -> K.chat_file(kb, chat, n) === nothing, ["../context.md", "context.md", ".x", "", "missing.png"])
        @test K.chat_file(kb, "nochat", "plot.svg") === nothing
        page = K.chat_file_response(K.chat_file(kb, chat, "page.html"))
        @test K.HTTP.header(page, "Content-Security-Policy") == "sandbox allow-scripts"
        @test K.HTTP.header(K.chat_file_response(joinpath(files, "plot.svg")), "Content-Type") == "image/svg+xml"
        K.ask_chat!(kb, "2609.00001", "And then?"; chat)
        for _ in 1:200
            last(K.chat_messages(kb, chat).messages).status == "thinking" || break
            sleep(0.05)
        end
        @test length(K.chat_messages(kb, chat).messages) == 4 && length(K.chats(kb, "2609.00001")) == 1
        @test_throws ErrorException K.ask_chat!(kb, "2609.00001", "  ")
        # A tutoring profile reaches the agent as a guideline not to be repeated, and is never stored: the
        # conversation keeps its hash, and passes it on again only when it changes.
        note = K.profile_note("- Stage: PhD student")
        @test occursin("- Stage: PhD student", note) && occursin("only as a guideline", note) && occursin("Include nothing", note)
        @test K.profile_note("  ") == "" && occursin("Never include anything from it", K.tutor_system(Config()))
        wait_reply(c; on = kb) = for _ in 1:200
            last(K.chat_messages(on, c).messages).status == "thinking" || break
            sleep(0.05)
        end
        n = length(sent)
        pc = K.ask_chat!(kb, "2609.00001", "Where to start?"; profile = "- Stage: PhD student"); wait_reply(pc)
        @test occursin("- Stage: PhD student", sent[end]) && length(sent) == n + 1
        K.ask_chat!(kb, "2609.00001", "And next?"; chat = pc, profile = "- Stage: PhD student"); wait_reply(pc)
        @test !occursin("Stage:", sent[end])                                         # unchanged: not sent again
        K.ask_chat!(kb, "2609.00001", "Simpler?"; chat = pc, profile = "- Stage: Undergraduate"); wait_reply(pc)
        @test occursin("- Stage: Undergraduate", sent[end])                          # changed: sent again
        stored = K.query(kb, "SELECT * FROM chats WHERE id = ?", (pc,))
        @test !any(v -> v isa AbstractString && occursin("Stage:", v), values(first(stored)))
        @test !any(m -> occursin("Stage:", m.text), K.chat_messages(kb, pc).messages)
        # The tutor on another agent Kaimon runs, which reads the paper's text rather than its PDF.
        codex = Summarizer(; name = "codex-agent", kind = :agent, model = "acp:codex", reads = :text)
        other = open_kb(Config(; data_dir = kb.config.data_dir, collection_prefix = "zemi_test", summarizers = [s, api, pdf, codex],
                               summarizer = "agent-t", code_summarizer = "api-t", judge = "agent-t", tutor = "codex-agent", layers = Layer[]))
        oc = K.ask_chat!(other, "2609.00001", "What is new?"); wait_reply(oc; on = other)
        @test last(K.chat_messages(other, oc).messages).status == "done"
        @test occursin("The paper's text is in paper.txt", sent[end]) && !occursin("paper.pdf", sent[end])
        close(other)
        # One question: the preamble and attachments are files in the agent's directory, removed after.
        pdf = tempname() * ".pdf"
        write(pdf, "%PDF-1.4")
        answer = K.ask(s, "system", "What do you see?"; preamble = "The paper.", pdfs = [pdf])
        @test answer == "Seen: $(basename(pdf)), preamble.txt"
        @test !any(startswith("ask-"), readdir(K.agents_dir("agent-t")))

        # A codebase: files in batches, then its directories and the whole; only what changed is redone.
        repo = mktempdir()
        mkpath(joinpath(repo, "src"))
        write(joinpath(repo, "README.md"), "# Demo\n\n" * repeat("A demo package that adds numbers. ", 12))
        write(joinpath(repo, "src", "Demo.jl"), "module Demo\n" * join("add$i(a, b) = a + b + $i\n" for i in 1:20) * "end\n")
        write(joinpath(repo, "src", "More.jl"), join("more$i() = $i\n" for i in 1:40))
        code = add_codebase!(kb, repo; name = "Demo")
        K.parse_code!(kb, code)
        before = length(opened)
        @test K.agent_summarize_code!(kb, s, code; batch_chars = 400) == 3 + 1 + 1   # 3 files, src/, the codebase
        calls = length(opened) - before
        @test total(s, code) == (37 * calls, 11 * calls, 2100 * calls, 380 * calls)
        @test K.agent_summarize_code!(kb, s, code) == 0
        write(joinpath(repo, "src", "More.jl"), join("more$i() = $i + 1\n" for i in 1:40))
        K.parse_code!(kb, code)
        @test K.agent_summarize_code!(kb, s, code) == 1 + 1 + 1                       # More.jl, src/, the codebase
        # A file the agent passes over is asked for once more.
        write(joinpath(repo, "src", "More.jl"), join("more$i() = $i + 2\n" for i in 1:40))
        K.parse_code!(kb, code)
        skip_file[] = true
        @test K.agent_summarize_code!(kb, s, code) == 1 + 1 + 1 && !skip_file[]
        retried = only(r for r in summaries(kb, code; summarizer = s.name) if isequal(r.input_tokens, 74))
        @test (retried.cache_read_tokens, retried.cache_creation_tokens) == (4200, 760)
        @test any(startswith(f, "files-1-again") for f in readdir(K.agents_dir("agent-t", code)))
        @test only(x.text for x in summaries(kb, code; summarizer = "agent-t") if startswith(x.unit, "p:")) == "A demo.\nTopics: demo"
        # Agents that return only the older counters still have measurable input and output.
        delete!(usage, "cacheReadTokens")
        delete!(usage, "cacheCreationTokens")
        @test isequal(K.summary_turn(s, mktempdir(), "Read the folder."; system = "Test"), (37, 11, missing, missing))
        close(kb)
    end
    finally
        K.AGENT_CALL[] = saved
    end
end

@zset "agents opened on any agent Kaimon runs" begin
    # Kaimon holds an agent to its tools one way for the Claude CLI and another for an ACP agent
    # (`only` is refused for one), and the two name their file tools differently.
    asked = Ref{Dict{String,Any}}()
    saved = K.AGENT_CALL[]
    K.AGENT_CALL[] = (name, args) -> (asked[] = args; K.JSON.json(Dict("agent_id" => args["id"])))
    dir = mktempdir()
    try
        opened(model; kw...) = (K.open_agent(dir; id = "a", model, kw...); asked[])
        claude = opened("opus"; tools = ["mcp__kaimon__zemi_search"])
        @test claude["permission"] == "default" && claude["only"] === true
        @test claude["allowed_tools"] == [K.file_tools(dir); "mcp__kaimon__zemi_search"]
        for model in ("acp:codex", "acp:opencode:opencode/minimax-m3", "acp:gemini")
            a = opened(model; tools = ["mcp__kaimon__zemi_search"], effort = "medium")
            @test a["model"] == model && a["permission"] == "specialist" && !haskey(a, "only")
            @test a["allowed_tools"] == ["read", "write", "edit", "mcp__kaimon__zemi_search"]
            @test a["confine_allow"] == K.agent_reads(dir)
        end
        @test opened("ollama:qwen3:14b")["only"] === true            # a local model: as the CLI
        @test K.acp_model("acp:codex") && !K.acp_model("opus") && !K.acp_model("ollama:qwen3:14b")
        # What each agent reads of a paper: as much as its config asks, as far as the agent can. Claude
        # reads the PDF; Codex the text and the figures; an OpenCode model what its config says, found
        # when it was chosen; other agents and local models the text.
        reads(model, r = :pdf) = K.reading(K.Summarizer(; name = "s", kind = :agent, model, reads = r))
        @test reads("opus") == reads("acp:claude") == reads("acp:claude:sonnet") == :pdf
        @test reads("acp:codex") == :figures && reads("acp:gemini") == reads("ollama:qwen3:14b") == :text
        @test reads("acp:opencode:opencode/minimax-m3") == :pdf && reads("acp:opencode:opencode/minimax-m3", :figures) == :figures
        @test reads("opus", :text) == reads("acp:codex", :text) == :text && reads("opus", :figures) == :figures
        @test K.reads_pdf(K.Summarizer(; name = "s", kind = :agent, model = "opus")) &&
              !K.reads_pdf(K.Summarizer(; name = "s", kind = :agent, model = "acp:codex"))
        # OpenCode is asked what its models take in, once for each provider.
        saved_models = K.OPENCODE_MODELS[]
        lists = Ref(0)
        K.OPENCODE_MODELS[] = provider -> (lists[] += 1; provider == "zen" ? """
            zen/sees
            {
              "id": "sees",
              "capabilities": {"input": {"text": true, "image": true, "pdf": false}}
            }
            zen/reads
            {
              "id": "reads",
              "capabilities": {"input": {"text": true, "image": true, "pdf": true}}
            }
            zen/words
            {
              "id": "words",
              "capabilities": {"input": {"text": true, "image": false}}
            }
            """ : error("no provider $provider"))
        try
            empty!(K.OPENCODE_INPUTS)
            @test K.agent_reading("acp:opencode:zen/reads") == :pdf && K.agent_reading("acp:opencode:zen/sees") == :figures
            @test K.agent_reading("acp:opencode:zen/words") == K.agent_reading("acp:opencode:zen/other") == :text && lists[] == 1
            @test K.agent_reading("acp:opencode:gone/x") == K.agent_reading("acp:opencode") == :text && lists[] == 2
        finally
            K.OPENCODE_MODELS[] = saved_models
            empty!(K.OPENCODE_INPUTS)
        end
        # A shared service runs only agents whose tools Kaimon binds: not Codex or Gemini, which run their own.
        @test K.agent_tools_bound("opus") && K.agent_tools_bound("ollama:qwen3:14b") && K.agent_tools_bound("acp:claude") &&
              K.agent_tools_bound("acp:opencode:opencode/minimax-m3")
        @test !K.agent_tools_bound("acp:codex") && !K.agent_tools_bound("acp:gemini:gemini-3-pro")
        @test K.acp_parts("acp:opencode:opencode/glm-5") == ("opencode", "opencode/glm-5") && K.acp_parts("acp:codex") == ("codex", "")
        shared = K.ServiceConfig(; mode = :shared)
        @test_throws "Kaimon does not hold to its folder" K.validate(Config(; service = shared, tutor = "codex-agent"))
        @test K.validate(Config(; service = shared, tutor = "opencode-agent")) isa Config
        @test K.validate(Config(; tutor = "codex-agent")) isa Config                      # one person's own agent
        offered(c) = [m["id"] for m in K.model_choices_json(c)]
        @test "opencode-agent" in offered(Config(; service = shared)) && !any(in(offered(Config(; service = shared))), ("codex", "gemini"))
        @test all(in(offered(Config())), ("codex", "gemini", "opencode-agent"))
    finally
        K.AGENT_CALL[] = saved
    end
end

@zset "hosted models" begin
    HTTP, JSON = K.HTTP, K.JSON
    keyfile = tempname()
    write(keyfile, "# The key:\n\nsk-test\n")
    @test K.resolve_key("file:$keyfile", "t") == "sk-test" && K.resolve_key("", "t") == ""
    placeholder = tempname()
    write(placeholder, "# Paste the key on the next line.\n\n")
    @test_throws ErrorException K.resolve_key("file:$placeholder", "t")
    withenv("ZEMI_TEST_KEY" => "from-env") do
        @test K.resolve_key("env:ZEMI_TEST_KEY", "t") == "from-env"
    end
    @test_throws ErrorException K.resolve_key("file:/nonexistent/key", "t")
    @test_throws ErrorException K.resolve_key("plain-key", "t")
    # A model's refusal, thrown in one of the tasks that summarize, is told as itself: no task, no stack trace.
    e = try asyncmap(_ -> K.upstream_failed("Summarizer s answered HTTP 401: expired"), 1:2; ntasks = 2); nothing catch e; e end
    @test !(e isa K.Refusal) && K.failure_message(e) == "Summarizer s answered HTTP 401: expired"
    @test K.error_status(e) == 502 && K.reason(e) == "Summarizer s answered HTTP 401: expired"
    @test K.failure_message(ErrorException("plain")) == "plain"
    # OpenCode's key: one typed on the setup page, else its login, else OPENCODE_API_KEY (a container's).
    data = mktempdir()
    withenv("XDG_DATA_HOME" => data, "OPENCODE_API_KEY" => nothing, "ZEMI_CONFIG" => joinpath(data, "config", "config.toml")) do
        @test_throws "no OPENCODE_API_KEY set" K.resolve_key("opencode", "t")
        withenv(() -> (@test K.resolve_key("opencode", "t") == "from-env"), "OPENCODE_API_KEY" => "from-env")
        mkpath(joinpath(data, "opencode"))
        write(joinpath(data, "opencode", "auth.json"), K.JSON.json(Dict("opencode" => Dict("key" => "from-login"))))
        withenv(() -> (@test K.resolve_key("opencode", "t") == "from-login"), "OPENCODE_API_KEY" => "from-env")
        K.write_private(joinpath(data, "config", "opencode_key"), "typed\n")
        @test K.resolve_key("opencode", "t") == "typed"
    end

    seen = Dict{String,Any}()
    port = 18000 + rand(0:999)
    # A stand-in for an OpenAI-compatible API: embeddings come back out of order, as the API allows.
    server = HTTP.serve!("127.0.0.1", port) do req
        body = JSON.parse(String(req.body))
        seen[req.target] = (; auth = HTTP.header(req, "Authorization"), body)
        endswith(req.target, "/embeddings") || return HTTP.Response(200, JSON.json(Dict(
            "choices" => [Dict("message" => Dict("content" => "ok"))], "usage" => Dict())))
        data = [Dict("index" => i - 1, "embedding" => [Float64(length(t)), 1.0]) for (i, t) in enumerate(body["input"])]
        HTTP.Response(200, JSON.json(Dict("data" => reverse(data))))
    end
    try
        l = Layer(; name = "hosted", model = "m", unit = :chunk, url = "http://127.0.0.1:$port/v1", key = "file:$keyfile")
        @test K.embed(Config(), l, ["a", "bbb", "cc"]) == [Float32[1, 1], Float32[3, 1], Float32[2, 1]]
        @test seen["/v1/embeddings"].auth == "Bearer sk-test" && seen["/v1/embeddings"].body["model"] == "m"
        # Each summarizer sends its own request fields: a temperature by default, or what it names.
        K.complete(Summarizer(; name = "a", url = "http://127.0.0.1:$port/a", model = "m"), "s", "p")
        K.complete(Summarizer(; name = "b", url = "http://127.0.0.1:$port/b", model = "m",
                              request = Dict{String,Any}("reasoning_effort" => "low")), "s", "p")
        @test seen["/a/chat/completions"].body["temperature"] == 0.2
        b = seen["/b/chat/completions"].body
        @test b["reasoning_effort"] == "low" && !haskey(b, "temperature")
        # A PDF goes ahead of the prompt as a file part.
        pdf = tempname() * ".pdf"
        write(pdf, "%PDF-1.4 test")
        K.complete(Summarizer(; name = "c", url = "http://127.0.0.1:$port/c", model = "m"), "s", "the prompt"; pdfs = [pdf])
        parts = seen["/c/chat/completions"].body["messages"][2]["content"]
        @test parts[1]["type"] == "file" && parts[1]["file"]["filename"] == basename(pdf)
        @test parts[1]["file"]["file_data"] == "data:application/pdf;base64," * K.base64encode("%PDF-1.4 test")
        @test parts[2] == Dict("type" => "text", "text" => "the prompt")
    finally
        close(server)
    end
end

@zset "JSON in LLM replies" begin
    @test K.reply_json("{\"a\": \"mischaracterizes \\(p\\).\"}", "t")["a"] == "mischaracterizes \\(p\\)."     # LaTeX in a string
    @test K.reply_json("{\"a\": \"C:\\\\(x) and \\\\\\\\\"}", "t")["a"] == "C:\\(x) and \\\\"                   # real escaped backslashes
    @test K.reply_json("{\"a\": \"\\upsilon, \\u00e9, a\\nb\"}", "t")["a"] == "\\upsilon, é, a\nb"
    # Quotation marks a model left unescaped inside a string are read as text.
    @test K.reply_json("{\"why\": \"whether the \"last intact chain\" holds\", \"n\": 2}", "t") ==
          Dict("why" => "whether the \"last intact chain\" holds", "n" => 2)
    @test_throws "does not parse" K.reply_json("{\"a\": [1 2]}", "t")
    @test K.reply_json("Here: {\"a\": [1]} as asked", "t")["a"] == [1]
    @test_throws ErrorException K.reply_json("no object here", "t")
end

@zset "judging summaries" begin
    HTTP, JSON = K.HTTP, K.JSON
    port = 18000 + rand(0:999)
    # A judge that rates by content, so scores reach the right summarizer however the letters are shuffled.
    calls = Ref(0)
    server = HTTP.serve!("127.0.0.1", port) do req
        calls[] += 1
        content = JSON.parse(String(req.body))["messages"][2]["content"]
        prompt = content isa String ? content : join((p["text"] for p in content if p["type"] == "text"), "\n")
        verdict = Dict(m[1] => Dict("accuracy" => occursin("careful", m[2]) ? 5 : 2, "coverage" => 4, "specificity" => 3,
                                    "errors" => occursin("careful", m[2]) ? String[] : ["made up"])
                       for m in eachmatch(r"\[([A-Z])\]\n(.*?)(?=\n\n\[|\n\nThe summarizers)"s, prompt))
        HTTP.Response(200, JSON.json(Dict("choices" => [Dict("message" => Dict("content" => JSON.json(verdict)))], "usage" => Dict())))
    end
    try
        kb = open_kb(temp_config(layers = Layer[]))
        add_papers!(kb, ["2609.00001"])
        piece(kind, text, sec) = K.Piece(kind, 1, (0.0, 0.0, 0.0, 0.0), text, sec, kind == :heading ? 1 : 0, "")
        sections = [K.Section(1, 1, "1", "1. One", "1. One", 1, 1), K.Section(2, 1, "2", "2. Two", "2. Two", 1, 1)]
        K.store_parse!(kb, "2609.00001", K.ParsedPaper(1, [piece(:heading, "1. One", 1), piece(:paragraph, repeat("First words. ", 30), 1),
                                                          piece(:heading, "2. Two", 2), piece(:paragraph, repeat("Second words. ", 30), 2)], sections))
        pid = K.paper_id(kb, "2609.00001")
        for ord in 1:2, (name, text) in ("careful" => "A careful summary.", "sloppy" => "A sloppy summary.")
            K.execute!(kb, "INSERT INTO summaries VALUES (?, ?, ?, 'm', 1, 'x', ?, 1, 1, ?, NULL, NULL, NULL)", (pid, "s:2609.00001:$ord", name, text, K.now_iso()))
        end
        judge = Summarizer(; name = "judge", url = "http://127.0.0.1:$port", model = "m")
        r = judge_summaries(kb, judge, ["sloppy", "careful"]; ids = ["2609.00001"], sections = 5)
        @test [s.summarizer for s in r.summary] == ["careful", "sloppy"]
        careful = first(r.summary)
        @test careful.sections == 2 && careful.accuracy == 5.0 && careful.sections_with_errors == 0.0
        @test last(r.summary).accuracy == 2.0 && last(r.summary).errors_per_section == 1.0
        @test length(r.details) == 4 && isempty(r.failed)
        n = calls[]
        @test judge_summaries(kb, judge, ["sloppy", "careful"]; ids = ["2609.00001"], sections = 5).summary == r.summary
        @test calls[] == n                                         # verdicts are stored, not paid for twice
        @test occursin("First words.", K.judge_preamble(K.read_paper(kb, "2609.00001")))
        close(kb)
    finally
        close(server)
    end
end

@zset "summaries" begin
    HTTP, JSON = K.HTTP, K.JSON
    calls = Ref(0)
    port = 18000 + rand(0:999)
    # A stand-in for an OpenAI-compatible chat completions endpoint.
    server = HTTP.serve!("127.0.0.1", port) do req
        calls[] += 1
        content = JSON.parse(String(req.body))["messages"][2]["content"]
        prompt = content isa String ? content : join((p["text"] for p in content if p["type"] == "text"), "\n")
        # Replies depend on their input, as a real model's do.
        reply = occursin("\"document_type\"", prompt) ?
                    """Here it is: {"document_type": "journal article", "venue": "Design Journal", "year": 1999,
                    "authors": ["Ada Lovelace"], "category": "cs.MA", "secondary_categories": ["cs.AI"],
                    "research_areas": ["engineering design"], "methods": ["agent-based search"], "applications": ["gear trains"],
                    "keywords": ["agents", "Pareto"], "one_line": "Agents design machines.", "relevance": 2,
                    "relevance_note": "Design optimization, as in MBSE."}""" :
                occursin("Section summaries:", prompt) ? "Paper summary.\nTopics: a, b" :
                "Summary of a section ($(length(prompt)) characters)."
        HTTP.Response(200, JSON.json(Dict("choices" => [Dict("message" => Dict("content" => reply))],
            "usage" => Dict("prompt_tokens" => 10, "completion_tokens" => 5))))
    end
    try
        s = Summarizer(; name = "fake", url = "http://127.0.0.1:$port", model = "fake-model")
        kb = open_kb(temp_config(summarizers = [s], summarizer = "fake", code_summarizer = "fake", judge = "fake", layers = Layer[]))
        add_papers!(kb, ["2609.00001"])
        piece(kind, text, sec) = K.Piece(kind, 1, (0.0, 0.0, 0.0, 0.0), text, sec, kind == :heading ? 1 : 0, "")
        sections = [K.Section(1, 1, "1", "1. One", "1. One", 1, 1), K.Section(2, 1, "2", "2. Two", "2. Two", 1, 1),
                    K.Section(3, 1, "", "References", "References", 1, 1)]
        parsed(two) = K.ParsedPaper(1, [piece(:heading, "1. One", 1), piece(:paragraph, repeat("First words. ", 30), 1),
                                        piece(:heading, "2. Two", 2), piece(:paragraph, two, 2),
                                        piece(:heading, "References", 3), piece(:reference, "A. Author 2020", 3)], sections)
        K.store_parse!(kb, "2609.00001", parsed(repeat("Second words. ", 30)))

        @test summarize_paper!(kb, s, "2609.00001") == 3   # two sections and the paper; not References
        @test calls[] == 3
        @test summarize_paper!(kb, s, "2609.00001") == 0   # nothing changed, nothing sent
        @test calls[] == 3
        ss = summaries(kb, "2609.00001")
        @test [x.unit for x in ss] == ["p:2609.00001", "s:2609.00001:1", "s:2609.00001:2"]
        @test startswith(ss[1].text, "Paper summary") && ss[2].section == "1. One" && ss[2].input_tokens == 10

        # A changed section is rewritten, and so is the paper summary that reads it.
        K.store_parse!(kb, "2609.00001", parsed(repeat("Different words. ", 30)))
        @test summarize_paper!(kb, s, "2609.00001") == 2

        # Sections that swap numbers keep their summaries: only the paper's, whose input order changed, is asked for.
        swapped = [K.Section(1, 1, "2", "2. Two", "2. Two", 1, 1), K.Section(2, 1, "1", "1. One", "1. One", 1, 1),
                   K.Section(3, 1, "", "References", "References", 1, 1)]
        K.store_parse!(kb, "2609.00001", K.ParsedPaper(1, [piece(:heading, "2. Two", 1), piece(:paragraph, repeat("Different words. ", 30), 1),
                                                           piece(:heading, "1. One", 2), piece(:paragraph, repeat("First words. ", 30), 2),
                                                           piece(:heading, "References", 3), piece(:reference, "A. Author 2020", 3)], swapped))
        before_swap = calls[]
        @test summarize_paper!(kb, s, "2609.00001") == 1 && calls[] == before_swap + 1

        us = K.units(kb, Layer(; name = "t", model = "m", unit = :section, source = "fake"), "2609.00001")
        @test length(us) == 2 && all(u -> occursin("Summary of a section", u.text), us)
        @test only(K.units(kb, Layer(; name = "t", model = "m", unit = :paper, source = "fake"), "2609.00001")).key == "p:2609.00001"

        # A classification is stored whole; the record takes the category, authors and year it lacked.
        c = classify!(kb, "2609.00001"; summarizer = "fake")
        @test c["methods"] == ["agent-based search"] && classification(kb, "2609.00001")["relevance"] == 2
        p = K.paper_row(kb, "2609.00001")
        @test p.primary_category == "cs.MA" && K.json_list(p.authors) == ["Ada Lovelace"] && p.published == "1999"
        data = K.paper_json(K.site_paper(kb, "2609.00001"; related = false))
        @test any(r -> r["label"] == "Relevance" && startswith(r["value"], "2 of 3, related"), data["classification"])
        # A section's text is sent when it is opened, not carried in the page's data.
        @test data["sections"][1]["text"] == "Full text, p. 1" && !occursin("Different words.", K.JSON.json(data))
        st = K.section_text_json(kb, "2609.00001", 1)
        @test [b["kind"] for b in st["blocks"] if b["kind"] != "heading"] == ["paragraph"] &&
              startswith(only(b for b in st["blocks"] if b["kind"] == "paragraph")["text"], "Different words.")
        @test st["pdf"] && all(b -> b["page"] isa Integer && length(b["box"]) == 4, st["blocks"])
        # A related codebase links to its page in the code section, a related paper to its own.
        sp = K.site_paper(kb, "2609.00001"; related = false)
        near = [(; doc_id = "code-demo", title = "Demo", score = 0.9), (; doc_id = "2609.00002", title = "Other", score = 0.8)]
        related = K.paper_json(K.SitePaper((f == :related ? near : getfield(sp, f) for f in fieldnames(K.SitePaper))...))["related"]
        @test [(r["slug"], r["page"]) for r in related] == [("code-demo", "code/code-demo/"), ("2609-00002", "papers/2609-00002")]
        @test occursin("Methods: agent-based search", K.format_classification(c))

        # A codebase: directories are summarized from what they hold, and adding a file (which shifts
        # every section number) reuses what was written instead of asking again.
        repo = mktempdir()
        mkpath(joinpath(repo, "src"))
        write(joinpath(repo, "src", "long.jl"), "\"Adds.\"\nadd(a, b) = a + b\n" * repeat("# more explanation of adding\n", 20))
        write(joinpath(repo, "src", "tiny.jl"), "x = 1\n")
        cid = add_codebase!(kb, repo; name = "Repo")
        ingest_summaries(id) = (K.parse_code!(kb, id); summarize_paper!(kb, s, id))
        @test ingest_summaries(cid) == 3                          # long.jl, src/, the project; tiny.jl is too short
        src_summary = only(x for x in summaries(kb, cid) if x.section == "src/")
        write(joinpath(repo, "a.jl"), "b = 2\n")                 # sorts first: every number shifts
        before_add = calls[]
        ingest_summaries(cid)
        @test calls[] == before_add                               # everything reused
        @test only(x for x in summaries(kb, cid) if x.section == "src/").text == src_summary.text
        @test [x.section for x in summaries(kb, cid) if x.section != "(paper)"] |> sort == ["src/", "src/long.jl"]

        # Ingesting classifies what it reads, once; a classifier that fails leaves the reading standing.
        r = only(ingest!(kb, [cid]))
        @test r.ok && r.classified && classification(kb, cid)["relevance"] == 2 && occursin(", classified", K.format_ingest([r]))
        before = calls[]
        @test !only(ingest!(kb, [cid])).classified && calls[] == before
        @test !only(ingest!(kb, [add_codebase!(kb, mktempdir(); name = "Other")]; classify = false)).classified
        broken_port = 18000 + rand(0:999)
        broken = HTTP.serve!(req -> HTTP.URI(req.target).path == "/models" ? HTTP.Response(200, "{}") : HTTP.Response(500, "down"),
                             "127.0.0.1", broken_port)
        try
            b = Summarizer(; name = "broken", url = "http://127.0.0.1:$broken_port", model = "m")
            kb2 = open_kb(temp_config(summarizers = [b], summarizer = "broken", code_summarizer = "broken", judge = "broken", layers = Layer[]))
            r = only(ingest!(kb2, [add_codebase!(kb2, repo; name = "Repo")]))
            @test r.ok && r.parsed && !r.classified && occursin("classifier", r.error) && classification(kb2, r.id) === nothing
            close(kb2)
        finally
            close(broken)
        end

        # Probe questions are written once per seed and stored; asking again sends nothing.
        before = calls[]
        qs = probe_questions(kb, s, ["2609.00001"])      # no abstract recorded, so only a specific one
        @test [q.kind for q in qs] == [:specific] && calls[] == before + 1
        @test probe_questions(kb, s, ["2609.00001"]) == qs && calls[] == before + 1
        @test length(probe_questions(kb, s, ["2609.00001"]; seed = 2)) == 1 && calls[] == before + 2
        close(kb)
    finally
        close(server)
    end
    @test_throws ErrorException validate_layers = K.validate(Config(; layers = [Layer(; name = "x", model = "m", unit = :chunk, source = "deepseek-flash")]))
end

@zset "agents confined" begin
    home = realpath(mktempdir())
    cfg = joinpath(home, "conf", "config.toml")
    mkpath(dirname(cfg))
    write(cfg, """
        data_dir = "$(joinpath(home, "data"))"
        [[layers]]
        name = "remote"
        model = "m"
        unit = "chunk"
        url = "https://embed.example.org"
        key = "file:$(joinpath(home, "keys", "embed"))"
        [shared]
        github_app = { client_id = "a", private_key = "$(joinpath(home, "keys", "app.pem"))" }
        """)
    write(K.settings_path(cfg), "[[shared.providers]]\nname = \"Campus\"\nissuer = \"https://id.example.org\"\n" *
                                "client_id = \"c\"\nclient_secret = \"file:$(joinpath(home, "keys", "oidc"))\"\n")
    c = K.load_config(cfg)
    keys = K.key_files(c; path = cfg)
    @test all(in(keys), joinpath.(home, "keys", ["embed", "oidc", "app.pem"]))          # from the file and its settings
    policy = K.confine_policy(c, joinpath(home, "kaimon-cache"); path = cfg)
    denied = Set(chopprefix(l, "deny ") for l in split(policy, '\n') if startswith(l, "deny "))
    @test dirname(cfg) in denied && c.data_dir in denied && K.backup_dir(c) in denied && K.agents_dir() in denied
    @test joinpath(home, "kaimon-cache") in denied && joinpath(home, "keys", "oidc") in denied
    @test joinpath(homedir(), ".ssh") in denied
    @test isempty(K.confinement_env(K.Config(; shared = K.SharedConfig(; confine_agents = false)), nothing))
    @test K.load_config(cfg).shared.confine_agents                                    # on unless turned off
    @test K.shared_config(Dict()).offer_notifications && !K.shared_config(Dict("offer_notifications" => false)).offer_notifications
    Sys.islinux() || @test isempty(@test_logs (:warn, r"not confined") K.confinement_env(c, nothing))

    # An agent reads what its folder links to, and its file tools stay in its folder.
    dir = mkpath(joinpath(home, "agent"))
    pdf = joinpath(home, "data", "paper.pdf")
    mkpath(dirname(pdf)); touch(pdf)
    symlink(pdf, joinpath(dir, "paper.pdf"))
    symlink(joinpath(home, "gone"), joinpath(dir, "dangling"))
    touch(joinpath(dir, "notes.md"))
    @test K.agent_reads(dir) == [realpath(pdf)]
    @test K.file_tools(dir) == ["Read(/$dir/**)", "Write(/$dir/**)", "Edit(/$dir/**)"]
end

@zset "rank fusion" begin
    ranked =["keyword" => ["c:p1:0", "c:p2:3"], "layer-b" => ["c:p2:3", "s:p3:1"]]
    f = fuse(ranked)
    @test K.ranked_papers(f) == ["p2", "p1", "p3"]          # p2 appears in both rankings
    @test Set(e.ranking for e in f.paper_evidence["p2"]) == Set(["keyword", "layer-b"])
    @test only(e for e in f.paper_evidence["p2"] if e.ranking == "layer-b").rank == 1
    @test f.max_score ≈ 2 / (K.RRF_K + 1)                   # first place in both rankings
    @test haskey(f.chunk_score, "c:p2:3") && !haskey(f.chunk_score, "s:p3:1")   # sections score papers only
    @test f.paper_chunks == Dict("p1" => ["c:p1:0"], "p2" => ["c:p2:3"])
    @test K.ranked_papers(fuse(ranked; weights = Dict("layer-b" => 0.0))) == ["p1", "p2"]
    @test K.ranked_papers(fuse(ranked; weights = Dict("keyword" => 0.1))) == ["p2", "p3", "p1"]
    # A larger k flattens rank differences: at k = 0 one first place outweighs two second places.
    two = ["a" => ["c:x:0", "c:y:0"], "b" => ["c:z:0", "c:y:0"], "c" => ["c:x:0"]]
    @test K.ranked_papers(fuse(two; k = 0))[1] == "x"
    # A summary layer counts with its text layer as one ranking: a record, not summarized, and a
    # paper with the same ranks score alike.
    layered = ["keyword" => ["c:rec:0", "c:p1:0"], "paper" => ["p:p1", "p:rec"], "paper-summary" => ["p:p1"]]
    @test K.ranked_papers(fuse(layered)) == ["p1", "rec"]
    g = fuse(layered; groups = Dict("paper-summary" => "paper"))
    @test g.paper_score["p1"] ≈ g.paper_score["rec"] && g.max_score ≈ 2 / (K.RRF_K + 1)
    @test [e.ranking for e in g.paper_evidence["p1"]] == ["keyword", "paper"]                      # its best in the group, the first of a tie
    ahead = fuse(["paper" => ["p:rec", "p:p1"], "paper-summary" => ["p:p1"]]; groups = Dict("paper-summary" => "paper"))
    @test only(e for e in ahead.paper_evidence["p1"]).ranking == "paper-summary" && ahead.paper_score["p1"] ≈ 1 / (K.RRF_K + 1)
    @test fuse(layered; groups = Dict("paper-summary" => "paper"), weights = Dict("paper-summary" => 2.0)).max_score ≈ 3 / (K.RRF_K + 1)
    # A document a ranking cannot find is scored on the rankings that can.
    unembedded = ["keyword" => ["c:new:0", "c:p1:0"], "chunks" => ["c:p1:0"]]
    @test K.ranked_papers(fuse(unembedded)) == ["p1", "new"]
    r = fuse(unembedded; reach = p -> p == "new" ? Set(["keyword"]) : nothing)
    @test K.ranked_papers(r) == ["new", "p1"] && r.paper_score["new"] ≈ r.max_score
    @test fuse(unembedded; reach = p -> Set{String}()).paper_score["p1"] ≈ fuse(unembedded).paper_score["p1"]   # found in both
    ls = [Layer(; name = "paper", model = "m", unit = :paper), Layer(; name = "paper-sum", model = "m", unit = :paper, source = "s"),
          Layer(; name = "section-n", model = "n", unit = :section), Layer(; name = "section", model = "m", unit = :section),
          Layer(; name = "section-sum", model = "m", unit = :section, source = "s"),
          Layer(; name = "other-sum", model = "x", unit = :section, source = "s"), Layer(; name = "chunk-sum", model = "m", unit = :chunk, source = "s")]
    @test K.ranking_groups(ls) == Dict("paper-sum" => "paper", "section-sum" => "section", "other-sum" => "section-n")
    # Tasks and findings: unweighted, and one named by its reference first.
    @test K.rrf_scores([1, 2], [2]) == Dict(1 => 1 / 11, 2 => 1 / 12 + 1 / 11)
    ids, score = K.rank_found([3], [1, 2], [2, 3])
    @test ids == [3, 1, 2] && sort(ids; by = id -> -score(id)) == [3, 2, 1] && score(3) == 1 + 1 / 12

    q(paper, kind) = ProbeQuestion(paper, kind, "q", "")
    prs = [K.ProbeRankings(q("p1", :broad), ranked), K.ProbeRankings(q("p3", :specific), ranked)]
    m = score_ranking(prs)
    @test m.mrr_broad ≈ 1 / 2 && m.hit1_broad == 0.0 && m.hit5_broad == 1.0
    @test m.mrr_specific ≈ 1 / 3 && m.mrr ≈ (1 / 2 + 1 / 3) / 2
    @test score_ranking(prs; weights = Dict("layer-b" => 0.0)).mrr_broad == 1.0
    @test score_ranking(prs; weights = Dict("layer-b" => 0.0)).mrr_specific == 0.0   # p3 is only in layer-b
end

@zset "design point" begin
    ranked = ["keyword" => ["c:p1:0", "c:p2:3"], "chunk-a" => ["c:p2:3"], "section-s" => ["s:p2:1"]]
    q(paper, kind) = ProbeQuestion(paper, kind, "q", "")
    cost(name, source; s, ms, bytes, ctx = 8000) = LayerCost(; layer = name, unit = :chunk, model = "m", source,
        seconds_per_paper = s, query_ms = ms, vectors_per_paper = 10, bytes_per_paper = bytes, context_chars = ctx)
    d = DesignData(; probes = [K.ProbeRankings(q("p2", :broad), ranked), K.ProbeRankings(q("p1", :specific), ranked)],
        layers = Dict("chunk-a" => cost("chunk-a", ""; s = 2.0, ms = 50, bytes = 1e6),
                      "section-s" => cost("section-s", "llm"; s = 1.0, ms = 30, bytes = 1e5, ctx = 100_000)),
        summaries = Dict("llm" => SummaryCost(; summarizer = "llm", dollars_per_paper = 0.01, seconds_per_paper = 20.0)),
        keyword_ms = 5.0, fetch_seconds_per_paper = 3.0, parse_seconds_per_paper = 1.0)

    all_on = design_point(d; weights = Dict("keyword" => 1.0, "chunk-a" => 1.0, "section-s" => 1.0), corpus = 100)
    @test all_on.rankings_used == 3 && all_on.embed.layers == 2
    @test all_on.llm_dollars ≈ 1.0                                   # 100 papers × $0.01
    @test all_on.ingest_hours ≈ 100 * (3 + 1 + 20 + 2 + 1) / 3600
    @test all_on.storage_gb ≈ 100 * 1.1e6 / 1e9
    @test all_on.query_ms ≈ 85 && all_on.embed.min_context_chars == 8000
    @test all_on.mrr_broad == 1.0                                    # p2 leads two of three rankings

    # A weight under the threshold drops the layer and everything it costs; the summarizer goes
    # with the last layer that reads its summaries.
    lean = design_point(d; weights = Dict("keyword" => 1.0, "chunk-a" => 0.02, "section-s" => 0.0), corpus = 100)
    @test lean.rankings_used == 1 && lean.llm_dollars == 0.0 && lean.storage_gb == 0.0
    @test lean.ingest_hours ≈ 100 * 4 / 3600 && lean.query_ms ≈ 5
    @test lean.mrr_specific == 1.0 && lean.mrr_broad == 0.5          # keyword alone puts p1 first
end

@zset "evaluation" begin
    # With no vector layers embedded, the rankings are just keyword search, which is enough to check
    # the scoring.
    kb = open_kb(temp_config(layers = Layer[]))
    add_papers!(kb, ["2609.00001", "2609.00002"])
    head(t) = K.Piece(:heading, 1, (0.0, 0.0, 0.0, 0.0), t, 1, 1, "")
    body(t) = K.Piece(:paragraph, 1, (0.0, 0.0, 0.0, 0.0), t, 1, 0, "")
    sections = [K.Section(1, 1, "1", "1. Body", "1. Body", 1, 1)]
    K.store_parse!(kb, "2609.00001", K.ParsedPaper(1, [head("1. Body"), body("Spawning corals release buoyant gamete bundles for reef replenishment.")], sections))
    K.store_parse!(kb, "2609.00002", K.ParsedPaper(1, [head("1. Body"), body("Seagrass beds grow where the water is shallow and clear.")], sections))
    passage(id) = K.scalar(kb, "SELECT c.text FROM chunks c JOIN papers p ON p.id = c.paper_id WHERE p.doc_id = ?", (id,))
    qs = [ProbeQuestion("2609.00001", :specific, "Which corals release buoyant gamete bundles?", passage("2609.00001")),
          ProbeQuestion("2609.00002", :specific, "Where do seagrass beds grow?", passage("2609.00002")),
          ProbeQuestion("2609.00002", :broad, "coral replenishment", "")]  # answered by the other paper
    ev = evaluate_rankings(kb, qs)
    row(level, kind, ranking) = only(r for r in ev.summary if r.level == level && r.kind == kind && r.ranking == ranking)
    kw = row(:paper, :specific, "keyword")
    @test kw.n == 2 && kw.hit1 == 1.0 && kw.mrr == 1.0
    broad = row(:paper, :broad, "fused")
    @test broad.hit1 == 0.0 && broad.mrr == 0.0
    @test Set(r.ranking for r in ev.summary) == Set(["keyword", "fused"])
    # The passage level: keyword search ranks passages, and finds each question's own.
    @test row(:passage, :specific, "keyword").hit1 == 1.0
    @test !any(r -> r.level == :passage && (r.kind == :broad || r.ranking == "fused"), ev.summary)
    close(kb)
end

@zset "papers by DOI" begin
    dir = mktempdir()
    write(joinpath(dir, "a.txt"), "%%MediaBox 0 0 612 792\n%%Font F1 Helvetica\nBT /F1 24 Tf 72 700 Td (Floods in a Small Catchment) Tj ET\n")
    run(`$MUTOOL create -o $(joinpath(dir, "a.pdf")) $(joinpath(dir, "a.txt"))`)
    port = 18000 + rand(0:999)
    server = K.HTTP.serve!("127.0.0.1", port) do req
        req.target == "/a.pdf" ? K.HTTP.Response(200, read(joinpath(dir, "a.pdf"))) : K.HTTP.Response(200, "<html>a publisher's page</html>")
    end
    copies = Dict("10.1/onarxiv" => (; arxiv = "2401.00002", pdfs = String[]), "10.1/open" => (; arxiv = nothing, pdfs = ["http://127.0.0.1:$port/a.pdf"]),
                  "10.1/page" => (; arxiv = nothing, pdfs = ["http://127.0.0.1:$port/page"]),
                  "10.1/second" => (; arxiv = nothing, pdfs = ["http://127.0.0.1:$port/page", "http://127.0.0.1:$port/a.pdf"]))
    saved = K.DOI_COPIES[]
    K.DOI_COPIES[] = (doi; contact = "") -> get(copies, doi, (; arxiv = nothing, pdfs = String[]))
    kb = open_kb(temp_config(layers = Layer[]))
    try
        # Its arXiv copy is that arXiv paper; its open PDF is read like an upload, with the source's title and the DOI.
        @test K.add_doi!(kb, "https://doi.org/10.1/OnArxiv"; source = "zotero") == "2401.00002"
        id = K.add_doi!(kb, "10.1/open"; title = "Floods in a small catchment", authors = ["Ada"], published = "2021", source = "zotero")
        p = K.paper_row(kb, id)
        @test startswith(id, "doc-") && p.title == "Floods in a small catchment" && p.doi == "10.1/open" && p.published == "2021"
        @test [m.source for m in K.mentions(kb, id)] == ["zotero"] && [m.source for m in K.mentions(kb, "2401.00002")] == ["zotero"]
        # Asked again, it is the paper already here; with no copy to read, or a page in place of one, there is none.
        @test K.add_doi!(kb, "10.1/open"; source = "zotero") == id
        @test K.add_doi!(kb, "10.1/page") === nothing && K.add_doi!(kb, "10.1/closed") === nothing
        # A copy that is a page is passed over for the next.
        @test startswith(something(K.add_doi!(kb, "10.1/second"), ""), "doc-")
        # A closed paper kept as a resource is no paper here: its copy, when one is found, is added.
        K.put_resource!(kb, "zotero", K.Resource(; key = "C1", title = "A closed paper", doi = "10.1/onarxiv2"); read = false)
        copies["10.1/onarxiv2"] = (; arxiv = "2401.00003", pdfs = String[])
        @test K.add_doi!(kb, "10.1/onarxiv2") == "2401.00003"
        # A copy OpenAlex does not know is searched for on arXiv by its title: the same title, and its DOI or an author's surname.
        meta(id, t, authors; doi = nothing) = K.PaperMeta(; doc_id = id, version = "v1", title = t, abstract = "", authors, published = "2020",
                                                          updated = "2020", primary_category = "physics.ao-ph", categories = ["physics.ao-ph"], doi)
        saved_search = K.ARXIV_TITLE_SEARCH[]
        K.ARXIV_TITLE_SEARCH[] = (t, c) -> [meta("2401.00009", "Rainfall over Bali", ["Rowan Hale"]), meta("2401.00004", "Rainfall over Bali", ["Bea Ng"])]
        try
            @test K.add_doi!(kb, "10.1/rain"; title = "Rainfall Over Bali", authors = ["Ng, Bea"]) == "2401.00004"
            @test K.add_doi!(kb, "10.1/snow"; title = "Snowfall over Bali", authors = ["Ng, Bea"]) === nothing
            @test K.add_doi!(kb, "10.1/rain2"; title = "Rainfall over Bali", authors = ["Ada Lovelace"]) === nothing
        finally
            K.ARXIV_TITLE_SEARCH[] = saved_search
        end
        @test_throws "Not a DOI" K.add_doi!(kb, " ")
    finally
        K.DOI_COPIES[] = saved
        close(server)
        close(kb)
    end
end

@zset "works by DOI" begin
    # A DOI in each of its spellings; arXiv's own DOI names the arXiv paper, not a work to look up.
    @test K.parse_doi("10.1137/0202019") == K.parse_doi("doi: 10.1137/0202019") == K.parse_doi("https://doi.org/10.1137/0202019.") == "10.1137/0202019"
    @test K.parse_doi("2401.00001") === nothing && K.work_doi("10.48550/arXiv.2401.00001") === nothing && K.work_doi("doc-0123456789") === nothing
    copies = Dict("10.1/onarxiv" => (; arxiv = "2401.00002", pdfs = String[]))
    records = Dict("10.1/closed" => K.Resource(; key = "10.1/closed", title = "Matching modulo associativity", type = "conference paper",
                                               authors = ["Rowan Hale", "Bea Ng"], date = "1993", doi = "10.1/closed",
                                               url = "https://doi.org/10.1/closed", note = "Discrimination nets for matching.",
                                               container = "Lecture Notes in Matching", publisher = "Ada Press"),
                   "10.1/onarxiv" => K.Resource(; key = "10.1/onarxiv", title = "Rewriting in practice", doi = "10.1/onarxiv"))
    records["10.1/other"] = K.Resource(; key = "10.1/other", title = "Bipartite matchings", type = "article", doi = "10.1/other")
    saved = (K.DOI_COPIES[], K.DOI_RESOURCE[], K.ARXIV_TITLE_SEARCH[])
    K.DOI_COPIES[] = (doi; contact = "") -> get(copies, doi, (; arxiv = nothing, pdfs = String[]))
    K.DOI_RESOURCE[] = (doi; contact = "") -> get(records, doi, nothing)
    K.ARXIV_TITLE_SEARCH[] = (t, c) -> K.PaperMeta[]
    kb = open_kb(temp_config(layers = Layer[]))
    try
        # One with a copy to read is that paper; a closed one is kept as a resource made from its record.
        @test K.add_papers!(kb, ["doi:10.1/OnArxiv"]) == ["2401.00002"]
        # Found once, the DOI names that paper without asking again.
        delete!(copies, "10.1/onarxiv")
        @test K.add_papers!(kb, ["10.1/onarxiv"]) == ["2401.00002"] && K.paper_with_doi(kb, "10.1/onarxiv") == "2401.00002"
        id = only(K.add_papers!(kb, ["https://doi.org/10.1/closed"]))
        r = K.resource_row(kb, id)
        @test K.is_resource(id) && r.source == "doi" && r.title == "Matching modulo associativity" && r.doi == "10.1/closed"
        @test r.container == "Lecture Notes in Matching" && r.publisher == "Ada Press" && r.note == "Discrimination nets for matching."
        @test [m.source for m in K.mentions(kb, id)] == ["added"]
        # Cited as the conference paper it is.
        bib = K.bib_entry(kb, id)
        @test startswith(bib, "@inproceedings{") && occursin("booktitle = {Lecture Notes in Matching}", bib) && occursin("doi = {10.1/closed}", bib)
        @test startswith(K.citation(kb, id), "Hale, R., & Ng, B. (1993). Matching modulo associativity.")
        # Named again, in any spelling, it is the one document; read, it is found by what its record says.
        @test K.add_papers!(kb, ["10.1/CLOSED", "doi:10.1/closed"]) == [id] && K.document_with_doi(kb, "10.1/Closed") == id
        @test only(K.ingest!(kb, ["10.1/closed"]; classify = false)).ok
        # A copy found later is added as the paper; the resource stays what it was.
        copies["10.1/closed"] = (; arxiv = "2401.00005", pdfs = String[])
        @test K.add_work!(kb, "10.1/closed") == "2401.00005" && K.is_resource(id)
        delete!(copies, "10.1/closed")
        # A DOI with no copy that OpenAlex does not know is refused, naming it.
        @test_throws "OpenAlex knows no work with DOI 10.1/nothing" K.add_papers!(kb, ["10.1/nothing"])
        # A library takes a work here by its DOI, and refuses one not here.
        @test K.library_source(kb, "doi:10.1/onarxiv") == (; kind = "paper", target = "2401.00002")
        @test_throws "add it first" K.library_source(kb, "10.1/other")
        # Dropped, a source leaves it out and a person is refused, at once when added through a job.
        other = only(K.add_papers!(kb, ["10.1/other"]))
        K.drop!(kb, other; by = "Ada", why = "Not ours")
        @test K.add_papers!(kb, ["10.1/other"]; source = "watch") == String[]
        @test_throws K.DroppedError K.add_papers!(kb, ["10.1/other"])
        @test_throws K.DroppedError K.start_adding(kb, ["10.1/other"]; read = false)
        # Added through a job, a DOI is looked up there, and its document is the job's.
        records["10.1/late"] = K.Resource(; key = "10.1/late", title = "Adaptive matching", type = "article", doi = "10.1/late")
        ids, job = K.start_adding(kb, ["10.1/late"]; read = false)
        wait(job.done)
        @test isempty(ids) && job.status == :done && job.ids == [K.document_with_doi(kb, "10.1/late")]
    finally
        K.DOI_COPIES[], K.DOI_RESOURCE[], K.ARXIV_TITLE_SEARCH[] = saved
        close(kb)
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
        # One it is unsure of is proposed, with its reason; the rest are kept; a placeholder is not brought in.
        lib = Dict(x.target => x for x in K.library(kb, "WE"))
        news = resource("Floods in the south")
        @test K.resource_row(kb, news).type == "news" && lib[news].status == "proposed" && occursin("perhaps a report", lib[news].why)
        @test lib["2401.00003"].status == "kept" && lib[resource("A digital elevation model")].status == "kept"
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

@zset "a paper uploaded that is already here" begin
    dir = mktempdir()
    page = """
        %%MediaBox 0 0 612 792
        %%Font F1 Helvetica
        BT /F1 24 Tf 72 700 Td (A Paper Read Twice) Tj ET
        BT /F1 10 Tf 72 650 Td (Abstract. Uploads of a paper the knowledge base has are that paper.) Tj ET
        """
    pdf(name, extra = "") = (write(joinpath(dir, "$name.txt"), page * extra);
                             run(`$MUTOOL create -o $(joinpath(dir, "$name.pdf")) $(joinpath(dir, "$name.txt"))`); joinpath(dir, "$name.pdf"))
    kb = open_kb(temp_config(layers = Layer[]))
    saved = K.UPLOAD_LOOKUP[]
    try
        # arXiv's PDF of a paper, stamped with its id on the first page, is that arXiv paper.
        stamped = pdf("stamped", "BT /F1 8 Tf 20 400 Td (arXiv:2401.00001v2  [physics.ao-ph]  3 Jan 2024) Tj ET\n")
        @test K.arxiv_stamp(stamped, kb.config) == "2401.00001" && K.arxiv_stamp(pdf("plain"), kb.config) === nothing
        @test add_pdf!(kb, stamped) == "2401.00001" && add_pdf!(kb, stamped) == "2401.00001"
        docs() = K.scalar(kb, "SELECT count(*) FROM papers WHERE doc_id LIKE 'doc-%'")
        @test docs() == 0 && only(mentions(kb, "2401.00001")).source == "upload"
        # Another file of a paper here, its published record giving the paper's DOI, is that paper.
        K.execute!(kb, "UPDATE papers SET doi = '10.1000/xyz' WHERE doc_id = '2401.00001'")
        K.UPLOAD_LOOKUP[] = (p; contact = "") -> (; title = "A Paper Read Twice", authors = String[], year = "2024",
                                                   journal_ref = nothing, doi = "10.1000/XYZ", abstract = nothing)
        files = length(readdir(K.pdf_dir(kb.config)))
        @test add_pdf!(kb, pdf("journal", "BT /F1 10 Tf 72 600 Td (Published in a journal.) Tj ET\n")) == "2401.00001"
        @test docs() == 0 && length(readdir(K.pdf_dir(kb.config))) == files      # nothing recorded, its copy not kept
        # Where the record can't be looked up, the upload is added, to be looked up again later.
        K.UPLOAD_LOOKUP[] = (p; contact = "") -> error("offline")
        other = add_pdf!(kb, pdf("other", "BT /F1 10 Tf 72 600 Td (Another version.) Tj ET\n"))
        @test startswith(other, "doc-") && ismissing(K.paper_row(kb, other).looked_up_at)
        # So is one whose lookup takes too long.
        K.UPLOAD_LOOKUP[] = (p; contact = "") -> (sleep(5); nothing)
        wait_was = K.UPLOAD_LOOKUP_WAIT[]
        K.UPLOAD_LOOKUP_WAIT[] = 0.2
        slow = try @timed add_pdf!(kb, pdf("slow", "BT /F1 10 Tf 72 600 Td (A slow record.) Tj ET\n")) finally K.UPLOAD_LOOKUP_WAIT[] = wait_was end
        @test slow.time < 4 && ismissing(K.paper_row(kb, slow.value).looked_up_at)
        K.remove_paper!(kb, slow.value)
        K.UPLOAD_LOOKUP[] = (p; contact = "") -> error("offline")
        @test K.already_read(kb, ["2401.00001", other]) == []                     # neither read yet
        # Uploaded again, its record stays as it was made (healed from the published one, say).
        K.execute!(kb, "UPDATE papers SET title = 'Healed title', authors = '[\"Ada Lovelace\"]' WHERE doc_id = ?", (other,))
        @test add_pdf!(kb, pdf("other", "BT /F1 10 Tf 72 600 Td (Another version.) Tj ET\n")) == other
        @test (K.paper_row(kb, other).title, K.paper_row(kb, other).authors) == ("Healed title", "[\"Ada Lovelace\"]")
        @test add_pdf!(kb, pdf("other", "BT /F1 10 Tf 72 600 Td (Another version.) Tj ET\n"); title = "Given") == other &&
              K.paper_row(kb, other).title == "Given"                             # but for what the upload gives
    finally
        K.UPLOAD_LOOKUP[] = saved
        close(kb)
    end
end

@zset "a dropped document is kept out" begin
    dir = mktempdir()
    write(joinpath(dir, "a.txt"), "%%MediaBox 0 0 612 792\n%%Font F1 Helvetica\nBT /F1 24 Tf 72 700 Td (A Survey of Wells) Tj ET\n")
    run(`$MUTOOL create -o $(joinpath(dir, "a.pdf")) $(joinpath(dir, "a.txt"))`)
    pdf = joinpath(dir, "a.pdf")
    saved_lookup, saved_copies = K.UPLOAD_LOOKUP[], K.DOI_COPIES[]
    K.UPLOAD_LOOKUP[] = (p; contact = "") -> nothing
    K.DOI_COPIES[] = (doi; contact = "") -> (; arxiv = nothing, pdfs = String[])
    K.READ_PUT[] = false
    kb = open_kb(temp_config(layers = Layer[]))
    try
        # Dropped, an arXiv paper is gone and listed with who dropped it and why.
        add_papers!(kb, ["2609.00001"])
        K.drop!(kb, "2609.00001"; by = "Ada", why = "Off topic")
        @test ismissing(K.paper_id(kb, "2609.00001"))
        d = only(K.dropped_documents(kb))
        @test (d.id, d.title, d.kind, d.by, d.why) == ("2609.00001", "2609.00001", "paper", "Ada", "Off topic")
        # A source bringing it leaves it out; a person adding it is told, and adding it anyway restores it.
        @test add_papers!(kb, ["2609.00001", "2609.00002"]; source = "watch") == ["2609.00002"]
        e = try add_papers!(kb, ["2609.00001"]); nothing catch e; e end
        @test e isa K.DroppedError && sprint(showerror, e) ==
              "2609.00001 (2609.00001) was dropped by Ada on $(first(K.now_iso(), 10)): Off topic. Adding it anyway restores it."
        @test K.error_status(e) == 409 && K.reason(e) == sprint(showerror, e)
        @test add_papers!(kb, ["2609.00001"]; anyway = true, by = "Rowan") == ["2609.00001"]
        @test isempty(K.dropped_documents(kb)) && K.restored_documents(kb) == Set(["2609.00001"])
        @test K.scalar(kb, "SELECT restored_by FROM dropped WHERE doc_id = '2609.00001'") == "Rowan"
        @test_throws "is not dropped" K.restore!(kb, "2609.00001")

        # An upload is kept out as its file and by its DOI.
        up = add_pdf!(kb, pdf)
        K.execute!(kb, "UPDATE papers SET doi = '10.1/wells' WHERE doc_id = ?", (up,))
        K.drop!(kb, up; by = "Ada")
        @test_throws K.DroppedError add_pdf!(kb, pdf)
        @test_throws K.DroppedError K.add_doi!(kb, "https://doi.org/10.1/WELLS"; source = "zotero")
        K.UPLOAD_LOOKUP[] = (p; contact = "") -> (; title = "A Survey of Wells", authors = String[], year = "2024",
                                                   journal_ref = nothing, doi = "10.1/wells", abstract = nothing)
        write(joinpath(dir, "b.txt"), read(joinpath(dir, "a.txt"), String) * "BT /F1 10 Tf 72 600 Td (Another file.) Tj ET\n")
        run(`$MUTOOL create -o $(joinpath(dir, "b.pdf")) $(joinpath(dir, "b.txt"))`)
        files = length(readdir(K.pdf_dir(kb.config)))
        @test_throws K.DroppedError add_pdf!(kb, joinpath(dir, "b.pdf"))
        @test length(readdir(K.pdf_dir(kb.config))) == files                       # its copy not kept
        @test add_pdf!(kb, pdf; anyway = true) == up && isempty(K.dropped_documents(kb))

        # A record is kept out by its source's key: the run counts it, and it comes back once restored.
        kb.config = K.with_config(kb.config; sources = Dict{String,Any}("zz-drop" => Dict{String,Any}()))
        noop(run) = nothing
        src = record_source!("zz-drop"; label = "Written up", every = 60, poll = noop, api = K.PLUGIN_API)
        meeting = (; key = "m1", title = "Pump review", date = "2026-10-02", sections = ["Notes" => "It held."])
        run1 = K.SourceRun(kb, src)
        id = put!(run1, meeting)
        K.drop!(kb, id; by = "Ada", why = "A test meeting")
        run2 = K.SourceRun(kb, src)
        @test put!(run2, meeting) === nothing && run2.dropped == 1 && ismissing(K.paper_id(kb, id))
        @test K.run_summary(run2) == "0 added, 0 changed, 0 skipped, 1 dropped kept out"
        K.restore!(kb, id; by = "Ada")
        @test put!(K.SourceRun(kb, src), meeting) == id && !ismissing(K.paper_id(kb, id))

        # A resource, by its title where it has no DOI; a codebase, by its repository.
        rid, _ = K.put_resource!(kb, "zotero", K.Resource(; key = "R1", title = "Well levels, 2020"); read = false)
        K.drop!(kb, rid; by = "Ada")
        @test_throws K.DroppedError K.put_resource!(kb, "zotero", K.Resource(; key = "R2", title = "Well Levels 2020"); read = false)
        @test first(K.put_resource!(kb, "zotero", K.Resource(; key = "R3", title = "Well levels, 2021"); read = false)) != rid
        code = K.link_repository!(kb, "https://github.com/ada/wells")
        K.drop!(kb, code; by = "Ada")
        @test_throws K.DroppedError K.link_repository!(kb, "https://github.com/ada/wells.git")
        @test K.link_repository!(kb, "https://github.com/ada/wells"; anyway = true) == code

        # The watch does not take in, nor the judge rate, a paper dropped here.
        K.drop!(kb, "2609.00002"; by = "Ada")
        K.execute!(kb, """INSERT INTO watch (doc_id, title, authors, abstract, published, category, score, area, area_score,
                          nearest, found_at, relevance, reason) VALUES ('2609.00002', 'P', '[]', '', '2026-10-10', 'x', 0.5, 'A', 0.5,
                          '[]', ?, 3, 'Central')""", (K.now_iso(),))
        @test K.take_watched!(kb; read_in_full = (ids, _) -> error("none"), record = ids -> error("none")) == (; read = String[], recorded = String[])
        @test "2609.00002" ∉ [c.id for c in K.daily_candidates(kb)]

        # Through the API: dropping with a reason, the list, a refusal that says why, restoring.
        call(method, target, body = Dict()) = (r = K.respond_local(kb, K.HTTP.Request(method, target,
                                                   ["X-Zemi" => "1", "Content-Type" => "application/json"], K.JSON.json(body)));
                                               (r.status, K.JSON.parse(String(r.body))))
        add_papers!(kb, ["2609.00003"])
        status, body = call("POST", "/api/actions", Dict("action" => "drop", "ids" => ["2609.00003"], "why" => "Duplicate"))
        @test status == 200
        @test timedwait(() -> K.get_job(body["job"]).status != :running, 30; pollint = 0.05) == :ok && K.get_job(body["job"]).status == :done
        listed = call("GET", "/api/dropped")[2]["dropped"]
        @test [(x["id"], x["why"]) for x in listed] == [("2609.00003", "Duplicate"), ("2609.00002", ""), (rid, "")]
        status, body = call("POST", "/api/documents", Dict("arxiv" => "2609.00003", "read" => false))
        @test status == 409 && body["dropped"]["id"] == "2609.00003" && occursin("Duplicate", body["error"])
        @test call("POST", "/api/dropped/restore", Dict("ids" => [x["id"] for x in listed])) ==
              (200, Dict("restored" => [x["id"] for x in listed]))
        @test isempty(call("GET", "/api/dropped")[2]["dropped"])
    finally
        K.UPLOAD_LOOKUP[], K.DOI_COPIES[] = saved_lookup, saved_copies
        K.READ_PUT[] = true
        close(kb)
    end
end

@zset "every figure and table of a paper" begin
    # Captions that name their figure or table and say what it shows; Roman-numbered tables read as paragraphs.
    cap(text; kind = "caption") = (; kind, text)
    found = K.captions([cap("Figure 3 follows the currents."), cap("FIG. 4. The tide."), cap("Fig. 2: X."), cap("Figure 4: again."),
                        cap("Figure 1. Not a caption."; kind = "paragraph"), cap("TABLE IV. Roman."; kind = "paragraph"), cap("Table 2: Two.")])
    @test [(c.kind, c.number, c.label) for c in found] == [("figure", 2, "Figure 2"), ("figure", 4, "Figure 4"), ("table", 2, "Table 2"), ("table", 4, "Table IV")]
    @test K.caption_number("XIV") == 14 && K.caption_number("12") == 12 && K.caption_number("Q") === nothing
    # Those numbered in series of their own follow the paper's own, a series at a time in the order they start.
    found = K.captions([cap("Annex, sheet S2. A section."), cap("Figure 2. Own."), cap("Fig. S1: Extra."), cap("Annex, sheet S1. A plan."),
                        cap("Supplementary Figure 1. More."), cap("Figure 1. Own."), cap("Table A1. Lettered.")])
    @test [(c.number, c.label) for c in found] == [(1, "Figure 1"), (2, "Figure 2"), (3, "Annex, Sheet S1"), (4, "Annex, Sheet S2"),
                                                   (5, "Figure S1"), (6, "Supplementary Figure 1"), (1, "Table A1")]
    # Mentions in an analysis's text, and each figure the analysis picked placed after the paragraph first discussing it.
    @test K.figure_mentions("Figs. 2 and 4 compare; Figure 3b too; FIG. 2 again; Table II lists; the configuration 3") ==
          [("figure", "", 2), ("figure", "", 4), ("figure", "", 3), ("table", "", 2)]
    @test K.figure_mentions("figure 5 and Fig. IV") == [("figure", "", 5)]            # a figure's number is in digits
    @test K.figure_mentions("Figs. S1 and S2, Supplementary Table 3, sheets S4 & S5, the map 2 and the roadmap 3") ==
          [("figure", "s", 1), ("figure", "s", 2), ("table", "supplementary", 3), ("figure", "sheet s", 4), ("figure", "sheet s", 5), ("figure", "map", 2)]
    md = "Intro.\n\nThe result is in Fig. 2.\n\n```math\na\n\nFig. 9\n```\n\nTable II lists them.\n\n## On Fig. 7\n"
    placed = K.figure_places(md, Dict(("figure", "", 2) => 2, ("table", "", 2) => 3, ("figure", "", 7) => 7))
    @test placed[1:3] == [7, "Intro.\n\nThe result is in Fig. 2.", 2] && placed[5:6] == [3, "## On Fig. 7"]
    @test placed[4] == "```math\na\n\nFig. 9\n```\n\nTable II lists them."         # a math block kept whole
    dir = mktempdir()
    pdf = joinpath(dir, "figures.pdf")
    write(joinpath(dir, "page1.txt"), """
        %%MediaBox 0 0 612 792
        %%Font F1 Helvetica
        BT /F1 18 Tf 72 740 Td (Figures Everywhere) Tj ET
        BT /F1 10 Tf 72 715 Td (Abstract. A paper with two figures on its page, to cut both of them from it.) Tj ET
        0 0 1 rg 100 520 200 150 re f
        BT /F1 4 Tf 110 600 Td (A legend inside the figure, long but narrow, which is no running text.) Tj ET
        BT /F1 9 Tf 72 500 Td (Figure 1. A blue box, the first figure, with a caption that spans the page.) Tj ET
        BT /F1 10 Tf 72 470 Td (Body text between the figures, long enough to read as a paragraph, as Fig. 2 shows.) Tj ET
        1 0 0 rg 100 260 200 150 re f
        BT /F1 9 Tf 72 240 Td (Figure 2: A red box, the second figure.) Tj ET
        """)
    write(joinpath(dir, "page2.txt"), """
        %%MediaBox 0 0 612 792
        %%Font F1 Helvetica
        BT /F1 10 Tf 72 740 Td (A paragraph that opens the second page, long enough to be read as running text here.) Tj ET
        BT /F1 9 Tf 72 700 Td (Table 1. Two numbers and their names.) Tj ET
        BT /F1 9 Tf 100 680 Td (alpha 1.0) Tj ET
        BT /F1 9 Tf 400 680 Td (third column) Tj ET
        BT /F1 9 Tf 100 666 Td (beta 2.0) Tj ET
        BT /F1 10 Tf 72 620 Td (Running text after the table, a sentence long enough to read as a paragraph of words.) Tj ET
        BT /F1 9 Tf 72 560 Td (TABLE II. Roman numbered.) Tj ET
        BT /F1 9 Tf 100 540 Td (gamma 3.0) Tj ET
        BT /F1 10 Tf 72 500 Td (More running text after the second table, again long enough to read as a paragraph.) Tj ET
        """)
    write(joinpath(dir, "page3.txt"), """
        %%MediaBox 0 0 612 792
        %%Font F1 Helvetica
        BT /F1 10 Tf 72 740 Td (Running text that opens the third page, long enough to be read as a paragraph here.) Tj ET
        BT /F1 9 Tf 150 700 Td (delta 4.0) Tj ET
        BT /F1 9 Tf 150 686 Td (epsilon 5.0) Tj ET
        BT /F1 9 Tf 72 660 Td (TABLE III. Set below its rows, as some journals set their tables.) Tj ET
        BT /F1 10 Tf 72 620 Td (Running text after the third table, a sentence long enough to read as a paragraph.) Tj ET
        """)
    # A drawing at the end, numbered in a series of its own, on a page turned to fit it, its
    # caption at the foot of the page.
    write(joinpath(dir, "page4.txt"), """
        %%MediaBox 0 0 792 612
        %%Font F1 Helvetica
        0 0.5 0 rg 40 150 710 400 re f
        BT /F1 9 Tf 72 80 Td (Annex, sheet S1. A green box at the end of the paper, set at the foot of its page.) Tj ET
        """)
    run(`$MUTOOL create -o $pdf $(joinpath(dir, "page1.txt")) $(joinpath(dir, "page2.txt")) $(joinpath(dir, "page3.txt")) $(joinpath(dir, "page4.txt"))`)
    kb = open_kb(temp_config(layers = Layer[]))
    saved = K.UPLOAD_LOOKUP[]
    K.UPLOAD_LOOKUP[] = (p; contact = "") -> nothing
    try
        id = add_pdf!(kb, pdf)
        @test only(ingest!(kb, [id])).ok
        # Reading it cut every figure and table, once, as WebP images at 300 DPI.
        folder = K.figures_dir(kb.config, id)
        files = ["fig-1.webp", "fig-2.webp", "fig-3.webp", "table-1.webp", "table-2.webp", "table-3.webp"]
        @test [f.file for f in K.paper_figures(kb, id)] == files && sort(readdir(folder)) == files
        @test read(joinpath(folder, "fig-1.webp"), 12)[9:12] == b"WEBP"
        r1 = K.figure_region(K.query(kb, "SELECT kind, page, x0, y0, x1, y1, text FROM blocks WHERE paper_id = ? ORDER BY ord", (K.paper_id(kb, id),)), "Figure 1")
        @test all(abs.(K.image_size(joinpath(folder, "fig-1.webp")) .- ((r1.x1 - r1.x0) * 300 / 72, (r1.y1 - r1.y0) * 300 / 72)) .<= 1)
        @test [f.label for f in K.paper_figures(kb, id)] == ["Figure 1", "Figure 2", "Annex, Sheet S1", "Table 1", "Table II", "Table III"]
        K.execute!(kb, "INSERT INTO kv VALUES ('daily_figures_swept', 'x')")
        @test K.start_figure_sweep(kb) === nothing                                 # nothing left to sweep
        blocks = K.query(kb, "SELECT kind, page, x0, y0, x1, y1, text FROM blocks WHERE paper_id = ? ORDER BY ord", (K.paper_id(kb, id),))
        t = K.figure_region(blocks, "Table 1")
        @test t.page == 2 && t.y0 > 90 && t.y1 < 175                               # below its caption, above the text after it
        @test t.x1 > 300                                                           # as wide as its rows, past its caption
        f1 = K.figure_region(blocks, "Figure 1")
        @test f1.y0 < 125                                                          # from the top of the box, past its own legend
        t3 = K.figure_region(blocks, "Table III")
        @test t3.page == 3 && t3.y1 < 132 && t3.y0 < 95                          # above its caption, where its rows are
        @test K.figure_region(blocks, "Table II").page == 2                        # "II" is not "I"
        odd = K.pdf_odd_pages(kb.config, pdf)
        @test collect(keys(odd)) == [4] && odd[4] == (792.0, 612.0)                # the one page turned to fit its drawing
        s1 = K.figure_region(blocks, "Sheet S1"; odd)
        @test s1.page == 4 && (s1.x0, s1.y0, s1.x1) == (0.0, 0.0, 792.0) && s1.y1 > 462     # the page it has to itself
        @test K.figure_region(blocks, "Sheet S1").x1 < 750                         # not the margins of the paper's text
        write(joinpath(folder, "fig-9.webp"), "left from before")
        write(joinpath(folder, "fig-1.png"), "cut as PNG before")
        @test length(K.cut_paper_figures!(kb, id)) == 6 && sort(readdir(folder)) == files   # what is no longer cut goes
        # The analysis's picks point at the paper's figures; one not found is kept, to try again.
        picks = [Dict{String,Any}("label" => "Figure 2", "why" => "The red one."), Dict{String,Any}("label" => "Table 1", "why" => "Numbers."),
                 Dict{String,Any}("label" => "Figure 7", "why" => "None."), Dict{String,Any}("label" => "Annex, Sheet S1", "why" => "Drawn.")]
        @test K.cut_figures!(kb, id, picks) == 3 && picks[1]["file"] == "fig-2.webp" && picks[2]["file"] == "table-1.webp" && !haskey(picks[3], "file")
        @test picks[4]["file"] == "fig-3.webp"
        # Sent as they are looked at, in either theme; the site's build copies only the picks of the days.
        slug = K.page_slug(id)
        @test [f["src"] for f in K.figures_json(kb, id)][1] == "/api/figures/$slug/fig-1.webp"
        @test K.figure_file(kb, slug, "fig-1.webp") == joinpath(folder, "fig-1.webp")
        @test K.figure_file(kb, slug, "fig-1.webp"; theme = "dark") == joinpath(folder, "fig-1-dark.webp") && isfile(joinpath(folder, "fig-1-dark.webp"))
        @test K.figure_file(kb, slug, "../x.webp") == "" && K.figure_file(kb, slug, "fig-1.svg") == ""
        get(target) = K.respond_local(kb, K.HTTP.Request("GET", target))
        served = get("/api/figures/$slug/table-1.webp")
        @test served.status == 200 && K.HTTP.header(served, "Content-Type") == "image/webp" && get("/api/figures/$slug/fig-9.webp").status == 404
        @test K.JSON.parse(String(get("/api/figures?id=$id").body))[4]["label"] == "Table 1"
        @test [f["key"] for f in K.figures_json(kb, id)] == ["figure::1", "figure::2", "figure:sheet s:1", "table::1", "table::2", "table::3"]
        # For agents: picked by label, found where the text mentions them, and a page as an image.
        figs = K.paper_figures(kb, id)
        @test [f.label for f in K.pick_figures(figs, "2, Table II, fig. 1, Sheet S1")] == ["Figure 2", "Table II", "Figure 1", "Annex, Sheet S1"]
        @test_throws "No Fig. 7" K.pick_figures(figs, "Fig. 7")
        @test only(K.figure_mentions_in(kb, id)[("figure", "", 2)]).page == 1
        @test K.page_image(kb, id, 2)[2:4] == b"PNG"
        @test_throws "no page 9" K.page_image(kb, id, 9)
        data = K.paper_json(K.site_paper(kb, id; related = false))
        @test (data["figures"], data["tables"]) == (3, 3) && !occursin("fig-1.webp", K.JSON.json(data))   # the images on demand
        site = mktempdir()
        @test isempty(K.site_figures!(kb, joinpath(site, "figures"), Set{String}())) && !isdir(joinpath(site, "figures"))
        # A day from before every figure was cut: its picks' files in the day's folder, brought over once.
        K.execute!(kb, "DELETE FROM kv WHERE key = 'daily_figures_swept'")
        old = mkpath(joinpath(kb.config.data_dir, "daily", "2026-10-01"))
        write(joinpath(old, "$slug-1.png"), "old cut")
        K.execute!(kb, "INSERT INTO daily (day, doc_id, source, why, status, analysis, figures, computable, picked_at) VALUES ('2026-10-01', ?, 'library', 'Why.', 'done', 'Text.', ?, '{}', ?)",
                   (id, K.JSON.json([Dict("label" => "Figure 1", "why" => "Blue.", "file" => "$slug-1.png")]), K.now_iso()))
        job = K.start_figure_sweep(kb)
        timedwait(() -> job.finished !== nothing, 60)
        @test job.status == :done && isempty(readdir(old)) && K.start_figure_sweep(kb) === nothing
        d = only(dailies(kb))
        @test only(d.figures)["file"] == "fig-1.webp" && [g["file"] for g in d.gallery] == files
        built = K.site_figures!(kb, joinpath(site, "figures"), Set{String}())[id]["fig-1.webp"]     # a day's pick is built in
        @test built["width"] == K.image_size(joinpath(folder, "fig-1.webp"))[1] ÷ 2 && built["dark"] == "fig-1-dark.webp"
        @test isfile(joinpath(site, "figures", slug, "fig-1-dark.webp"))
        day = Dict(K.daily_pages(kb, dailies(kb)).data)["2026-10-01/index"]
        @test day["gallery"] == Dict("figures" => 3, "tables" => 3, "discussed" => ["fig-1.webp"]) && only(day["figures"])["file"] == "fig-1.webp"
        @test only(K.daily_figures(kb, "2026-10-01")).type == "image/webp"
        @test occursin("## Its other figures\n\n- Figure 2: Figure 2: A red box", K.format_daily(kb)) && occursin("- Table II: TABLE II.", K.format_daily(kb))
        # Figures cut before they were WebP: the sweep converts the PNG images, without cutting them again,
        # and the records and the day's picks name the WebP images.
        for f in files
            png = replace(f, ".webp" => ".png")
            K.save_image(joinpath(folder, png), K.load_image(joinpath(folder, f)))
            K.execute!(kb, "UPDATE figures SET file = ? WHERE file = ?", (png, f))
        end
        K.execute!(kb, "UPDATE daily SET figures = replace(figures, '.webp', '.png')")
        foreach(f -> rm(joinpath(folder, f)), filter(f -> !endswith(f, ".png"), readdir(folder)))
        @test endswith(K.figure_file(kb, slug, "fig-1.png"; theme = "dark"), "fig-1-dark.png")   # its copy for the other theme, as PNG
        K.execute!(kb, "UPDATE figure_cuts SET at = (SELECT parsed_at FROM parses x WHERE x.paper_id = figure_cuts.paper_id)")
        before = K.fingerprints(kb, [id])[id]
        @test K.png_figure_papers(kb) == [id]
        job = K.start_figure_sweep(kb)
        timedwait(() -> job.finished !== nothing, 60)
        @test job.status == :done && K.start_figure_sweep(kb) === nothing
        @test [f.file for f in K.paper_figures(kb, id)] == files && sort(readdir(folder)) == files
        @test only(only(dailies(kb)).figures)["file"] == "fig-1.webp"
        @test K.query(kb, "SELECT file_sha FROM figure_cuts") == K.query(kb, "SELECT file_sha FROM parses")   # not cut again
        @test K.fingerprints(kb, [id])[id] != before                    # cut here, its data changed: to publish again
        # A paper read again (by a newer parser, say) has its figures cut again from the new reading.
        K.execute!(kb, "UPDATE figure_cuts SET at = '2000-01-01T00:00:00Z'")
        @test !K.figures_cut(kb, id) && any(r -> r.id == id, K.query(kb, K.uncut_sql()))
        job = K.start_figure_sweep(kb)
        timedwait(() -> job.finished !== nothing, 60)
        @test job.status == :done && K.figures_cut(kb, id) && length(K.paper_figures(kb, id)) == 6 && K.start_figure_sweep(kb) === nothing
        # A read paper whose figures were never cut has them cut once, by the sweep.
        K.execute!(kb, "DELETE FROM figure_cuts")
        K.execute!(kb, "DELETE FROM figures")
        job = K.start_figure_sweep(kb)
        timedwait(() -> job.finished !== nothing, 60)
        @test job.status == :done && length(K.paper_figures(kb, id)) == 6 && K.start_figure_sweep(kb) === nothing
        K.remove_paper!(kb, id)
        @test !isdir(folder) && isempty(K.query(kb, "SELECT * FROM figures"))
    finally
        K.UPLOAD_LOOKUP[] = saved
        close(kb)
    end
end

@zset "a paper's PDF through the API" begin
    kb = open_kb(temp_config(layers = Layer[]))
    record(id; version = missing) = K.execute!(kb, "INSERT INTO papers (doc_id, version, title, added_at) VALUES (?, ?, ?, ?)",
                                               (id, version, "Reef patches", K.now_iso()))
    get(target) = K.respond_local(kb, K.HTTP.Request("GET", target))
    # An upload read here: its file, inline.
    record("doc-0123456789")
    path = joinpath(K.pdf_dir(kb.config), K.pdf_filename("doc-0123456789", ""))
    write(path, "%PDF-1.4 uploaded")
    K.execute!(kb, "INSERT INTO files VALUES (?, ?, 'x', 17, ?)", (K.paper_id(kb, "doc-0123456789"), path, K.now_iso()))
    r = get("/api/pdf/doc-0123456789")
    @test r.status == 200 && String(r.body) == "%PDF-1.4 uploaded"
    @test K.HTTP.header(r, "Content-Type") == "application/pdf" && startswith(K.HTTP.header(r, "Content-Disposition"), "inline")
    # An upload whose PDF is elsewhere, a paper not here, a codebase: none.
    record("doc-abcdefabcd")
    r = get("/api/pdf/doc-abcdefabcd")
    @test r.status == 404 && occursin("uploaded to another knowledge base", K.JSON.parse(String(r.body))["error"])
    @test get("/api/pdf/2609.09999").status == 404
    record("code-reefs")
    @test get("/api/pdf/code-reefs").status == 404

    # An arXiv paper imported from another member's stream, read there: its PDF is fetched from arXiv
    # once and kept, and the paper stays as it was imported (not its own to publish, its figures not cut here).
    id = "2609.00002"
    record(id; version = "v2")
    pid = K.paper_id(kb, id)
    K.execute!(kb, "INSERT INTO parses VALUES (?, 'sha-there', ?, 3, ?)", (pid, K.PARSER_VERSION, K.now_iso()))
    K.execute!(kb, "INSERT INTO dataset_docs (doc_id, hash, imported_at, stream, fingerprint) VALUES (?, 'h', ?, 'ada-reefs', ?)",
               (id, K.now_iso(), K.fingerprints(kb, [id]; record = false)[id]))
    port = 18000 + rand(0:999)
    asked = String[]
    server = K.HTTP.serve!("127.0.0.1", port) do req
        push!(asked, req.target)
        req.target == "/$(id)v2" ? K.HTTP.Response(200, "%PDF-1.5 from arXiv") : K.HTTP.Response(404, "no")
    end
    saved = K.ARXIV_PDF[]
    K.ARXIV_PDF[] = "http://127.0.0.1:$port"
    try
        r = get("/api/pdf/$id")
        @test r.status == 200 && String(r.body) == "%PDF-1.5 from arXiv" && asked == ["/$(id)v2"]
        @test get("/api/pdf/$id").status == 200 && length(asked) == 1
        @test K.scalar(kb, "SELECT count(*) FROM files WHERE paper_id = ?", (pid,)) == 0
        @test isempty(K.own_documents(kb, [id])) && !any(r -> r.id == id, K.query(kb, K.uncut_sql()))
        # Reading it here later takes the file kept.
        @test K.fetch_pdf!(kb, id) == K.paper_pdf(kb, id) && length(asked) == 1
        # arXiv without it: the reason, not a PDF.
        record("2609.00003"; version = "v1")
        r = get("/api/pdf/2609.00003")
        @test r.status == 502 && occursin("arXiv answered HTTP 404", K.JSON.parse(String(r.body))["error"])
    finally
        K.ARXIV_PDF[] = saved
        close(server)
        close(kb)
    end
end

@zset "a folder dataset leaves out hidden files" begin
    # A dataset unpacked from an archive made on a Mac carries `._` files beside each file.
    store = K.DirStore(mktempdir())
    K.write_object!(store, "streams/demo.json", Vector{UInt8}("{\"documents\": {}}"))
    write(joinpath(store.dir, "streams", "._demo.json"), "\0\x05\x16\aMac OS X")
    write(joinpath(store.dir, ".DS_Store"), "x")
    mkpath(joinpath(store.dir, ".hidden")); write(joinpath(store.dir, ".hidden", "x.json"), "x")
    @test K.list_objects(store, "") == ["streams/demo.json"]
    @test collect(keys(K.read_streams(store))) == ["demo"]
end

@zset "Qdrant's API key" begin
    # A Qdrant that takes only its key, as the one Kaimon runs does.
    port = 19000 + rand(0:999)
    server = K.HTTP.serve!("127.0.0.1", port) do req
        K.HTTP.header(req, "api-key", "") == "s3cret" ? K.HTTP.Response(200, """{"result": {"collections": [{"name": "zemi_t"}]}, "status": "ok"}""") :
                                                       K.HTTP.Response(401, "Must provide an API key")
    end
    saved = qdrant_state()
    try
        K.Qdrant.use!("http://127.0.0.1:$port", "s3cret")
        @test K.Qdrant.ping() && K.Qdrant.list_collections() == ["zemi_t"]
        K.Qdrant.use!("http://127.0.0.1:$port")
        @test !K.Qdrant.ping()
        # The config names a Qdrant and the file its key is in; the client asks the config again as it goes.
        dir = mktempdir()
        write(joinpath(dir, "qdrant_key"), "s3cret\n")
        c = temp_config(; qdrant_url = "http://127.0.0.1:$port/", qdrant_key = "file:" * joinpath(dir, "qdrant_key"))
        @test K.qdrant_endpoint(c) == ("http://127.0.0.1:$port/", "s3cret")
        K.Qdrant.use!(() -> K.qdrant_endpoint(c))
        @test K.Qdrant.url() == "http://127.0.0.1:$port" && K.Qdrant.ping()
        @test K.same_qdrant("http://localhost:6333/", "http://127.0.0.1:6333")
    finally
        restore_qdrant!(saved)
        close(server)
    end
end

@zset "request bodies" begin
    req = K.HTTP.Request("POST", "/x", [], Vector{UInt8}("""{"a": 1}"""))
    @test K.json_body(req) == Dict("a" => 1) && K.json_body(req) == Dict("a" => 1)     # read twice, it is still there
    @test K.json_body(K.HTTP.Request("POST", "/x", [], UInt8[])) == Dict{String,Any}()
    form = K.HTTP.Request("POST", "/x", [], Vector{UInt8}("url=https%3A%2F%2Fexample.org&name=Bea"))
    @test K.form_body(form) == Dict("url" => "https://example.org", "name" => "Bea") && K.body_bytes(form) == Vector{UInt8}("url=https%3A%2F%2Fexample.org&name=Bea")
end

@zset "request times" begin
    saved = copy(K.METRICS)
    empty!(K.METRICS)
    try
        route(method, target) = K.metric_route(K.HTTP.Request(method, target), filter(!isempty, split(target, '/')))
        # Each request under the pattern it matched; long polls marked; the rest under their first parts.
        @test route("GET", "/api/tasks/EHS-12") == ("GET /api/tasks/:task", false)
        @test route("GET", "/api/tasks/changes") == ("GET /api/tasks/changes", true)
        @test route("GET", "/api/presence") == ("GET /api/presence", true) && route("POST", "/api/presence") == ("POST /api/presence", false)
        @test route("GET", "/api/nowhere/at/all") == ("GET /api/nowhere", false)
        @test route("GET", "/auth/sign-in") == ("GET /auth/sign-in", false) && route("GET", "/kb/papers") == ("site", false)
        # A request's work is done on the default threads: HTTP.jl's one interactive thread only waits.
        @test K.on_workers(() -> Threads.threadpool()) == :default
        # A route's first requests compile what they run, so they are counted but not timed.
        foreach(s -> K.record!("GET /api/x", 200, s), (5.0, 4.0, 0.010, 0.020, 0.030))
        K.record!("GET /api/x", 500, 0.040)
        x = only(m for m in K.metrics_json() if m["route"] == "GET /api/x")
        @test (x["count"], x["errors"], x["mean_ms"], x["p95_ms"], x["max_ms"]) == (6, 1, 25.0, 40.0, 40.0)
        foreach(_ -> K.record!("GET /api/w", 200, 25.0; waits = true), 1:3)
        K.record!("GET /api/y", 200, 0.001)
        @test [m["route"] for m in K.metrics_json()] == ["GET /api/x", "GET /api/y", "GET /api/w"]   # long polls last
        @test only(m for m in K.metrics_json() if m["route"] == "GET /api/y")["mean_ms"] === nothing
        # The latest times are kept for the percentile, the oldest given up.
        foreach(i -> K.record!("GET /api/z", 200, i / 1000), 1:1102)
        z = K.METRICS["GET /api/z"]
        @test length(z.recent) == K.METRIC_RECENT && minimum(z.recent) == 0.103 && K.percentile(z, 0.95) == 1.052
    finally
        empty!(K.METRICS)
        merge!(K.METRICS, saved)
    end
end

@zset "routes" begin
    # A literal part wins over a named one; `*paper` takes the rest of the path, slashes and all.
    r, path = K.find_route("GET", ["api", "tasks", "search"])
    @test r.pattern == "/api/tasks/search" && isempty(path)
    r, path = K.find_route("GET", ["api", "tasks", "KB-12"])
    @test r.pattern == "/api/tasks/:task" && path[:task] == "KB-12" && r.project == K.VIEW
    r, path = K.find_route("GET", ["api", "paper", "hep-th", "9901001"])
    @test r.pattern == "/api/paper/*paper" && path[:paper] == "hep-th/9901001"
    @test K.find_route("GET", ["api", "paper"]) === nothing
    @test K.find_route("DELETE", ["api", "tasks", "KB-12"]) === nothing
    # Declaring a route again, as Revise does, replaces it.
    n = length(K.ROUTES[])
    try
        K.route!(c -> 1, "GET", "/api/zz-test/:key"; project = K.VIEW)
        K.route!(c -> 2, "GET", "/api/zz-test/:key"; project = K.VIEW)
        @test length(K.ROUTES[]) == n + 1 && K.find_route("GET", ["api", "zz-test", "A"])[1].f(nothing) == 2
    finally
        K.ROUTES[] = filter(r -> r.pattern != "/api/zz-test/:key", K.ROUTES[])
    end
    # A route needing project access names the project.
    @test_throws ErrorException K.route!(c -> 1, "GET", "/api/zz-test"; project = K.VIEW)

    kb = open_kb(temp_config())
    try
        call(method, target) = (r = K.handle(kb, K.HTTP.Request(method, target)); (r.status, K.JSON.parse(String(r.body))))
        @test call("GET", "/api/zz-nothing")[1] == 404
        @test call("DELETE", "/api/status")[1] == 405
        # A task of a project that does not exist, or a reference that is no task's, is not found.
        @test call("GET", "/api/tasks/ZZ-1") == (404, Dict("error" => "No task ZZ-1"))
        @test call("GET", "/api/tasks/nonsense")[1] == 404
    finally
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

@zset "uploaded PDF, site and API" begin
    # A request refused with a reason is a warning in the log; any other failure, an error.
    req = K.HTTP.Request("POST", "/api/projects")
    @test_logs (:warn, "API request refused: A project's key is already TP") K.log_failure(req, ErrorException("A project's key is already TP"), [])
    @test_logs (:error, "API request failed") K.log_failure(req, BoundsError([1], 2), [])
    # The person is told the reason for a refusal, and of anything else only that it went wrong.
    @test K.client_message(ErrorException("No project ZZ")) == "No project ZZ"
    @test K.client_message(K.Refusal(404, "No task ZZ-1")) == "No task ZZ-1"
    # The status says why: none of that name, not permitted, not as asked, or the service's own failure.
    @test K.error_status.([K.Refusal(404, ""), K.Refusal(403, ""), ErrorException(""), BoundsError([1], 2)]) == [404, 403, 400, 500]
    @test !occursin("/", K.client_message(SystemError("opening /home/svc/.config/x", 2)))
    dir = mktempdir()
    pdf = joinpath(dir, "upload.pdf")
    write(joinpath(dir, "page.txt"), """
        %%MediaBox 0 0 612 792
        %%Font F1 Helvetica
        BT /F1 24 Tf 72 700 Td (A Test Paper Title) Tj ET
        BT /F1 10 Tf 72 650 Td (Abstract. We check that uploaded papers join the knowledge base.) Tj ET
        BT /F1 10 Tf 72 620 Td (Coral polyps are fed by algae living in their tissue.) Tj ET
        BT /F1 10 Tf 72 606 Td (The reef crest breaks the force of storm waves.) Tj ET
        """)
    run(`$MUTOOL create -o $pdf $(joinpath(dir, "page.txt"))`)
    # A stand-in summarizer, so reading the upload summarizes and classifies it the same everywhere.
    port = 18000 + rand(0:999)
    stand_in = K.HTTP.serve!("127.0.0.1", port) do req
        content = K.JSON.parse(String(req.body))["messages"][end]["content"]
        prompt = content isa String ? content : join((p["text"] for p in content if p["type"] == "text"), "\n")
        reply = occursin("\"document_type\"", prompt) ? """{"document_type": "journal article", "relevance": 1, "one_line": "It checks."}""" :
                occursin("Section summaries:", prompt) ? "Paper summary.\nTopics: checks" : "Summary of a section."
        K.HTTP.Response(200, K.JSON.json(Dict("choices" => [Dict("message" => Dict("content" => reply))],
                                              "usage" => Dict("prompt_tokens" => 10, "completion_tokens" => 5))))
    end
    kb = open_kb(temp_config(layers = Layer[], summarizers = [Summarizer(; name = "stand-in", url = "http://127.0.0.1:$port", model = "m")],
                             summarizer = "stand-in", code_summarizer = "stand-in", judge = "stand-in"))
    K._KB[] = kb
    try
        id = add_pdf!(kb, pdf; added_by = "Ada")
        @test startswith(id, "doc-") && add_pdf!(kb, pdf) == id    # the same file is the same paper
        p = K.paper_row(kb, id)
        @test p.title == "A Test Paper Title" && startswith(p.abstract, "We check")
        r = only(ingest!(kb, [id]))
        @test r.ok && r.parsed
        @test only(mentions(kb, id)).author == "Ada"
        # Described with a date but without arXiv's other metadata, and without an arXiv link.
        K.execute!(kb, """UPDATE papers SET published = '2026-09-01', updated = NULL, primary_category = NULL,
                          categories = NULL, version = NULL WHERE doc_id = ?""", (id,))
        text = K.format_paper(kb, id)
        @test occursin("Published 2026-09-01\n", text) && !occursin("arxiv.org", text)
        @test_throws ErrorException add_pdf!(kb, joinpath(dir, "page.txt"))
        @test_throws K.Refusal add_papers!(kb, ["doc-0000000000"])

        # Every paper's arrival is recorded, once: how it came, and who added it where known.
        add_papers!(kb, ["2609.00001"]; source = "watch", by = "Bea")
        add_papers!(kb, ["2609.00001"])
        @test [(m.source, m.author) for m in mentions(kb, "2609.00001")] == [("watch", "Bea")]
        @test occursin("https://arxiv.org/abs/2609.00001", K.format_paper(kb, "2609.00001"))
        @test_throws ErrorException add_papers!(kb, ["2609.00002"]; source = "elsewhere")

        # The site: a page per paper, index pages and the search data.
        K.execute!(kb, "UPDATE papers SET title = 'An arXiv paper', abstract = ?, metadata_at = 'x', primary_category = 'physics.ao-ph' WHERE doc_id = '2609.00001'",
                   ("Uses \$\\beta\$ and *stars*.",))
        site, public = joinpath(dir, "site"), joinpath(dir, "public")
        nav = write_site(kb, site, public; related = false)
        @test nav.papers == 2 && nav.topics == ["Atmospheric and oceanic physics" => "topics/physics-ao-ph.md"]
        upload_page = K.JSON.parsefile(joinpath(public, "kb-data", "papers", K.page_slug(id) * ".json"))
        @test upload_page["local"] && [(p["where"], p["author"]) for p in upload_page["posts"]] == [("Uploaded", "Ada")]
        # The lists of papers are drawn from papers.json: how each came, and each topic's page from its data file.
        @test occursin("<KBPaperList by=\"month\" />", read(joinpath(site, nav.timeline), String))
        listed = Dict(r["id"] => r for r in K.JSON.parsefile(joinpath(public, "papers.json")))
        @test startswith(only(listed[id]["arrivals"])["text"], "uploaded by Ada") &&
              startswith(only(listed["2609.00001"]["arrivals"])["text"], "added from the arXiv watch by Bea")
        @test listed["2609.00001"]["category_title"] == "Atmospheric and oceanic physics"
        @test K.JSON.parsefile(joinpath(public, "kb-data", "topics", "physics-ao-ph.json"))["title"] == "Atmospheric and oceanic physics"
        @test read(joinpath(site, "topics", "physics-ao-ph.md"), String) == K.template_markdown("topics")
        arxiv_page = K.JSON.parsefile(joinpath(public, "kb-data", "papers", "2609-00001.json"))
        @test arxiv_page["abstract"] == "Uses \$\\beta\$ and *stars*." && !arxiv_page["local"]   # as stored, for the page to render
        @test occursin("<KBSearch", read(joinpath(site, "index.md"), String))
        @test occursin("<KBStatusTables />", read(joinpath(site, nav.status), String))
        contents = K.JSON.parsefile(joinpath(public, "status.json"))
        @test contents["papers"]["recorded"] == 2 && contents["papers"]["uploaded"] == 1
        @test Dict("who" => "Ada", "papers" => 1) in contents["shared_by"]
        records = K.JSON.parsefile(joinpath(public, "papers.json"))
        @test Set(r["id"] for r in records) == Set([id, "2609.00001"])
        mtime0 = mtime(joinpath(site, "index.md"))
        write_site(kb, site, public; related = false)
        @test mtime(joinpath(site, "index.md")) == mtime0            # unchanged pages are not rewritten
        # A paper's page is a stub for the build, its content a data file; the template is built once.
        @test read(joinpath(site, "papers", "2609-00001.md"), String) == K.template_markdown("papers") ==
              read(joinpath(site, "templates", "paper.md"), String)
        @test K.JSON.parsefile(joinpath(public, "kb-data", "papers", "2609-00001.json"))["title"] == "An arXiv paper"

        # In the built site, a copy of the built template for each data file, and none left for one gone.
        built = mktempdir()
        tpl(path...) = joinpath(built, "kb", path...)
        write(mkpath(tpl("templates")) * "/paper.html", "<p>template</p>")
        assets(f) = joinpath(mkpath(joinpath(built, "assets")), f)
        write(assets("kb_templates_paper.md.H1.js"), "script"); write(assets("kb_templates_paper.md.H1.lean.js"), "lean")
        write(assets("kb_templates_paper.md.H1.lean.js"), "lean {\"relativePath\":\"kb/templates/paper.md\"}")
        foreach(s -> write(joinpath(mkpath(joinpath(built, "kb-data", "papers")), s * ".json"), "{}"), ("a-1", "b-2"))
        write(joinpath(mkpath(tpl("papers", "a-1")), "nb.html"), "a notebook's page")
        @test K.stamp_templates!(built) == 2 && read(tpl("papers", "b-2.html"), String) == "<p>template</p>"
        # Each copy's script names its own page, whose address VitePress then keeps.
        @test read(assets("kb_papers_b-2.md.H1.$(K.TEMPLATE_COPY).js"), String) == "script" &&
              read(assets("kb_papers_b-2.md.H1.$(K.TEMPLATE_COPY).lean.js"), String) == "lean {\"relativePath\":\"kb/papers/b-2.md\"}"
        @test K.stamp_templates!(built) == 0
        rm(joinpath(built, "kb-data", "papers", "b-2.json"))
        write(tpl("papers", "built.html"), "a page built for itself")
        K.stamp_templates!(built)
        @test !isfile(tpl("papers", "b-2.html")) && isfile(tpl("papers", "a-1.html")) && isfile(tpl("papers", "built.html"))
        @test !isfile(assets("kb_papers_b-2.md.H1.$(K.TEMPLATE_COPY).js")) && isfile(assets("kb_papers_a-1.md.H1.$(K.TEMPLATE_COPY).js"))
        @test isfile(tpl("papers", "a-1", "nb.html"))

        # The site served takes the knowledge base's changes without a build: data files and pages.
        @test K.refresh_site!(kb.config) === nothing                       # none served yet
        K.build_site!(kb.config; build = (out, log) -> begin
            write(mkpath(joinpath(out, "1")) * "/index.html", "home")
            write(mkpath(joinpath(out, "1", "kb", "templates")) * "/paper.html", "<p>template</p>")
        end)
        served = K.current_site(kb.config)
        @test K.refresh_site!(kb.config) >= 0 && read(joinpath(served, "kb", "papers", "2609-00001.html"), String) == "<p>template</p>"
        @test K.JSON.parsefile(joinpath(served, "kb-data", "papers", "2609-00001.json"))["title"] == "An arXiv paper"
        @test K.site_file(kb.config, "/kb/papers/not-copied-yet.html") == joinpath(served, "kb", "templates", "paper.html")
        # A paper changed changes no page the build compiles, so the refresh asks for no build.
        built = read(joinpath(served, K.BUILT_PAGES_FILE), String)
        K.execute!(kb, "UPDATE papers SET title = 'Retitled' WHERE doc_id = '2609.00001'")
        K.refresh_site!(kb.config)
        @test K.JSON.parsefile(joinpath(served, "kb-data", "papers", "2609-00001.json"))["title"] == "Retitled"
        @test read(joinpath(served, K.BUILT_PAGES_FILE), String) == built && !K.SITE.building
        K.execute!(kb, "UPDATE papers SET title = 'An arXiv paper' WHERE doc_id = '2609.00001'")

        # The API, keyword search only here since no layer is embedded.
        get(target) = (r = K.respond_local(kb, K.HTTP.Request("GET", target)); (r.status, K.JSON.parse(String(r.body))))
        status, body = get("/api/status")
        @test status == 200 && body["papers"] == 2 && body["processed"] == 1
        status, body = get("/api/search?q=reef+crest")
        @test status == 200 && body["hits"][1]["id"] == id && body["findings"] == []
        # Findings are a kind of their own: asked for alone, no documents are searched; with other kinds, none.
        @test K.search_kinds("") == (; kinds = nothing, documents = true, findings = true)
        @test K.search_kinds("paper, code") == (; kinds = ["paper", "code"], documents = true, findings = false)
        @test K.search_kinds("finding") == (; kinds = String[], documents = false, findings = true)
        @test get("/api/search?q=reef+crest&kinds=finding")[2]["hits"] == []
        top = body["hits"][1]
        @test only(top["evidence"])["ranking"] == "keyword" && only(top["evidence"])["rank"] == 1
        @test top["score"] ≈ top["max_score"]                  # first in the only ranking there is
        @test startswith(top["passages"][1]["evidence"][1]["matched"], "passage ")
        @test get("/api/search")[1] == 400
        @test get("/api/status")[2]["keyword"]["default"] == true
        # A site build running, and for how long, for the top bar.
        @test get("/api/status")[2]["building"] === nothing
        lock(() -> (K.SITE.building = true; K.SITE.started = K.Dates.now() - K.Dates.Second(90)), K.SITE_LOCK)
        @test get("/api/status")[2]["building"] in 89:92
        lock(() -> (K.SITE.building = false; K.SITE.started = nothing), K.SITE_LOCK)
        @test isempty(get("/api/search?q=reef+crest&keyword=0&layers=none")[2]["hits"])          # nothing left to search with
        @test get("/api/paper/$id")[2]["title"] == "A Test Paper Title"
        # The published record, once found, replaces what was read from the PDF, and its own abstract
        # stays; a title someone typed is kept. A paper is looked for once unless asked again.
        rec = (; title = "A Test Paper, as Published", authors = ["A. Author"], year = "2020",
               journal_ref = "J. Tests 1, 2 (2020)", doi = "10.1234/t", abstract = "Published abstract.")
        heal(; force = true) = K.heal_upload!(kb, id; force, lookup = (p; contact = "") -> rec)
        @test !heal(force = false)                                       # looked for when it was added
        @test heal() && K.paper_row(kb, id).title == rec.title && K.paper_row(kb, id).doi == "10.1234/t"
        @test K.paper_row(kb, id).journal_ref == rec.journal_ref && startswith(K.paper_row(kb, id).abstract, "We check")
        K.execute!(kb, "UPDATE papers SET title = 'My name for it' WHERE doc_id = ?", (id,))
        @test heal() && K.paper_row(kb, id).title == "My name for it"
        # A journal's name taken for the title is replaced, as no one's typed title; such uploads are looked up again.
        K.execute!(kb, "UPDATE papers SET title = 'J. Tests', looked_up_at = '2026-01-01' WHERE doc_id = ?", (id,))
        @test K.heal_upload!(kb, id; force = true, lookup = (p; contact = "") -> merge(rec, (; journal = "J. Tests"))) &&
              K.paper_row(kb, id).title == rec.title
        K.execute!(kb, "UPDATE papers SET title = 'A Test Paper Title' WHERE doc_id = ?", (id,))
        @test get("/api/paper/2609.99999")[1] == 404
        @test get("/api/nothing")[1] == 404
        @test get("/api/missing") == (200, [])          # nothing cited and lacking here
        # The upload was classified as it was read; without that, sync lists it to classify.
        @test classification(kb, id) !== nothing
        K.execute!(kb, "DELETE FROM classifications")
        plan = get("/api/sync")[2]                  # the upload is read but not classified; the arXiv paper is unread
        @test plan["unread"] == 1 && plan["job"] === nothing
        @test only(plan["tasks"])["action"] == "classify" && only(plan["tasks"])["page"] == "papers/$id"
        # Syncing, adding and the sources are on the Documents page; the Status page shows what the knowledge base holds.
        docs_page, status_page = read(joinpath(site, nav.manage), String), read(joinpath(site, nav.status), String)
        @test all(c -> occursin(c, docs_page), ("<KBSync", "<KBUpload", "<KBManager", "<KBSources"))
        @test occursin("<KBServices", status_page) && !occursin("<KBSync", status_page)

        # Managing documents: listing, and changes only from this machine's pages with the header.
        listing = get("/api/documents?q=test+paper")[2]
        @test listing["total"] == 1 && listing["documents"][1]["id"] == id && listing["documents"][1]["parsed"]
        @test get("/api/documents?state=recorded")[2]["documents"][1]["id"] == "2609.00001"
        @test get("/api/documents?state=uploaded")[2]["total"] == 1
        post(target, body; headers = ["X-Zemi" => "1", "Content-Type" => "application/json"]) =
            (r = K.respond_local(kb, K.HTTP.Request("POST", target, headers, body)); (r.status, K.JSON.parse(String(r.body))))
        remove = K.JSON.json(Dict("action" => "drop", "ids" => ["2609.00001"]))
        @test post("/api/actions", remove; headers = ["Content-Type" => "application/json"])[1] == 403
        @test post("/api/actions", remove; headers = ["X-Zemi" => "1", "Origin" => "https://example.com"])[1] == 403
        @test post("/api/actions", K.JSON.json(Dict("action" => "explode", "ids" => [id])))[1] == 400
        function finished(job)
            for _ in 1:600
                j = K.get_job(job)
                j.status == :running || return j
                sleep(0.05)
            end
            error("job $job did not finish")
        end
        status, body = post("/api/actions", remove)
        @test status == 200 && finished(body["job"]).status == :done
        @test ismissing(K.paper_id(kb, "2609.00001"))
        status, body = post("/api/documents", read(pdf); headers = ["X-Zemi" => "1", "Content-Type" => "application/pdf"])
        @test status == 200 && body["ids"] == [id] && finished(body["job"]).status == :done
        job = get("/api/jobs/$(body["job"])")[2]
        @test job["result"] isa String && job["ids"] == [id]

        # A refresh of the documents changed writes what a whole one would.
        part, whole = (mktempdir(), mktempdir()), (mktempdir(), mktempdir())
        write_site(kb, part...)
        add_papers!(kb, ["2609.00004"]; by = "Bea")
        K.execute!(kb, "UPDATE papers SET title = 'A fourth', metadata_at = 'x', primary_category = 'physics.comp-ph' WHERE doc_id = '2609.00004'")
        K.execute!(kb, "UPDATE papers SET title = 'Renamed' WHERE doc_id = ?", (id,))
        @test K.write_site_changes!(kb, part..., ["2609.00004", id]) == 2
        write_site(kb, whole...)
        json(root, path...) = K.JSON.parsefile(joinpath(root, path...))
        for f in ("2609-00004.json", K.page_slug(id) * ".json")
            @test json(part[2], "kb-data", "papers", f) == json(whole[2], "kb-data", "papers", f)
        end
        @test json(part[2], "papers.json") == json(whole[2], "papers.json")
        @test Set(readdir(joinpath(part[2], "kb-data", "topics"))) == Set(readdir(joinpath(whole[2], "kb-data", "topics"))) ∋ "physics-comp-ph.json"
        @test delete!(json(part[2], "status.json"), "at") == delete!(json(whole[2], "status.json"), "at")
        @test read(joinpath(part[2], K.BUILT_PAGES_FILE), String) == read(joinpath(whole[2], K.BUILT_PAGES_FILE), String)
        # A paper removed takes its files and its topic with it; a codebase changed needs the whole site.
        K.remove_paper!(kb, "2609.00004")
        K.write_site_changes!(kb, part..., ["2609.00004"])
        @test !isfile(joinpath(part[2], "kb-data", "papers", "2609-00004.json")) && !isfile(joinpath(part[2], "kb-data", "topics", "physics-comp-ph.json"))
        @test !any(r -> r["id"] == "2609.00004", json(part[2], "papers.json"))
        @test K.write_site_changes!(kb, part..., ["code-demo"]) === nothing
        # Jobs note what they changed; a change naming nothing is a change to everything.
        K.take_changes!()
        K.note_changes!(["a"]); K.note_changes!(["b"])
        @test K.take_changes!() == Set(["a", "b"])
        K.note_changes!(["a"]); K.note_changes!(String[]); K.note_changes!(["b"])
        @test K.take_changes!() === nothing
    finally
        K.shutdown()
        close(stand_in)
    end
end

@zset "tools" begin
    G = K.kaimon().KaimonGate
    empty!(K.JOBS)
    K.AUTOSYNC[] = false
    tools = create_tools(G.GateTool)
    @test Set(t.name for t in tools) ==
          Set(["search", "paper", "read", "figures", "figure", "page", "references", "similar", "ingest", "add_pdf", "ingest_code", "papers", "records", "status", "daily", "sync", "publish", "job_status",
               "notebooks", "notebook_read", "notebook_add_cell", "notebook_edit_cell", "notebook_run", "notebook_view", "notebook_inspect",
               "notebook_rename_cell", "notebook_delete_cell", "project_chat", "project_say",
               "projects", "tasks", "task", "next_task", "plan", "task_update", "task_note", "task_note_edit", "task_diff", "task_link", "project_create", "project_codebase", "library", "library_add", "milestones",
               "milestone_create", "milestone_update", "milestone_activate", "milestone_done", "task_wait", "task_search", "task_match", "task_status", "task_attach", "media_upload", "media", "task_note_remove",
               "findings", "finding", "finding_draft", "finding_update", "finding_comment", "finding_evidence", "ingest_history"])
    # Each says what it needs over /mcp; those that read the service's own disk are offered no one there.
    @test all(t -> t.need === nothing || t.need in K.PERMISSION_NAMES, K.TOOLS[])
    # Each permission is in one group of those the forms choose them by, with what it allows.
    grouped = [p for (_, ps) in K.PERMISSION_GROUPS for p in ps]
    @test sort(grouped) == sort(K.PERMISSION_NAMES)
    @test all(g -> all(p -> !isempty(p["description"]), g["permissions"]), K.permission_groups_json())
    @test [t.name for t in K.TOOLS[] if t.need === nothing] == ["add_pdf", "ingest_code"]
    # What an agent sees: every tool needs a description, and optional parameters must be keywords.
    for t in tools
        meta = G._reflect_tool(t)
        @test length(meta["description"]) > 40
        # Optional positionals bind from the front, so a caller could not skip one.
        @test all(a -> a["required"] || a["is_kwarg"], meta["arguments"])
    end
    search_args = Dict(a["name"] => a for a in G._reflect_tool(only(t for t in tools if t.name == "search"))["arguments"])
    @test search_args["query"]["required"] == true && search_args["limit"]["required"] == false
    K._KB[] = open_kb(temp_config())
    try
        # The shared knowledge base is exported by a name people do not give their own.
        @test K.default_kb() === K.kb() === K._KB[] && :default_kb in names(K) && !(:kb in names(K))
        add_papers!(K._KB[], ["2609.00001"])
        tool(name) = only(t for t in tools if t.name == name).handler
        @test occursin("1 recorded", tool("status")())
        @test occursin("2609.00001", tool("papers")())
        @test occursin("not parsed", tool("paper")("2609.00001"))
        @test occursin("No jobs", tool("job_status")())
    finally
        K.shutdown()
    end
end

@zset "a search naming papers by their arXiv ids" begin
    kb = open_kb(temp_config())
    add_papers!(kb, ["2610.00746", "2609.00001"])
    named, rest = K.named_papers(kb, "arXiv:2610.00746v2, hep-th/9901001 and 2609.00001 on reefs")
    @test named == ["2610.00746", "2609.00001"] && strip(replace(rest, r"[\s,]+" => " ")) == "and on reefs"
    @test isempty(first(K.named_papers(kb, "12610.00746 or 2610.007461 or 2601.00001")))   # inside a number, or not here
    # Named papers come first, in the order named, found by their id and as strong as a match can be.
    hits = K.search(kb, "2609.00001 2610.00746")
    @test [h.doc_id for h in hits] == ["2609.00001", "2610.00746"] && all(h -> h.score == h.max_score, hits)
    @test first(first(hits).evidence).ranking == "id" && K.ranking_label(kb.config, "id") == "arXiv id"
    @test first(K.search(kb, "larval transport in 2610.00746"; layers = String[])).doc_id == "2610.00746"
    close(kb)
end

@zset "a search for a passage word for word" begin
    kb = open_kb(temp_config(layers = [Layer(; name = "chunk-x", model = "m", unit = :chunk)]))
    note(key, text) = first(put_record!(kb, "notes", (; key, title = key, date = "2026-10-02", sections = ["Notes" => text]); read = false))
    counts = note("point counts", "Ten minutes per station, all birds seen or heard.")
    stations = note("stations", "Station minutes: ten per station, station minutes per ten, station per minutes ten.")
    foreach(id -> K.read_record!(kb, id), (counts, stations))
    q = "ten minutes per station"
    @test K.unit_paper(first(K.keyword_ranking(kb, q))) == stations          # more of the words, so first by BM25
    @test K.unit_paper.(K.verbatim_ranking(kb, q)) == [counts]
    @test K.unit_paper.(K.verbatim_ranking(kb, "TEN minute, per station!")) == [counts]   # as the index reads words
    @test isempty(K.verbatim_ranking(kb, "per station"))                     # too few words to name a passage
    hits = K.search(kb, q; layers = String[])
    @test [h.doc_id for h in hits] == [counts, stations] && first(hits).score == first(hits).max_score
    @test first(first(hits).evidence).ranking == "verbatim" && K.ranking_label(kb.config, "verbatim") == "word for word"
    @test first(first(first(hits).passages).evidence).ranking == "verbatim" && occursin("Ten minutes per station", first(first(hits).passages).text)
    @test first(K.search(kb, "per station"; layers = String[])).doc_id == stations          # a short query is ranked as before
    @test isempty(K.search(kb, q; layers = String[], keyword = false))                    # meaning only: not by its words
    @test [h.doc_id for h in K.search(kb, q; layers = String[], except = Set([counts]))] == [stations]
    # When more documents hold the words than are asked for, they do not pick out one.
    also = note("also", "We kept ten minutes per station there too.")
    K.read_record!(kb, also)
    @test length(K.verbatim_ranking(kb, q)) == 2
    @test all(e -> e.ranking != "verbatim", first(K.search(kb, q; layers = String[], limit = 1)).evidence)
    @test Set(h.doc_id for h in K.search(kb, q; layers = String[], limit = 2)) == Set([counts, also])

    # A ranking reaches the documents with units in its layer, and those of no layer (keyword) every one.
    K.execute!(kb, "INSERT INTO layers VALUES ('chunk-x', 'm', 'chunk', 3, 'c', '2026-10-02T00:00:00Z')")
    K.execute!(kb, "INSERT INTO embeddings VALUES ('chunk-x', ?, ?, 'sha', 'pt', '2026-10-02T00:00:00Z')",
               ("c:$stations:1", K.paper_id(kb, stations)))
    ranked = ["keyword" => ["c:$counts:1", "c:$stations:1"], "chunk-x" => ["c:$stations:1"]]
    reach = K.ranking_reach(kb, ranked, Dict{String,String}())
    @test reach(counts) == Set(["keyword"]) && reach(stations) == Set(["keyword", "chunk-x"]) && reach("elsewhere") === nothing
    close(kb)
end

# Needs network access to arXiv plus running Ollama and Qdrant; opt in with ZEMI_INTEGRATION=1.
if get(ENV, "ZEMI_INTEGRATION", "") == "1"
    @testset "end to end" begin
        cfg = temp_config(layers = [Layer(; name = "chunk-test", model = "nomic-embed-text", unit = :chunk,
            query_prefix = "search_query: ", doc_prefix = "search_document: ")])
        kb = open_kb(cfg)
        try
            r = only(ingest!(kb, ["1706.03762"]))
            @test r.ok && r.parsed && r.embedded["chunk-test"] > 10
            @test only(ingest!(kb, ["1706.03762"])).embedded["chunk-test"] == 0
            hits = search(kb, "attention for sequence transduction"; limit = 3)
            @test first(hits).doc_id == "1706.03762" && !isempty(first(hits).passages)
        finally
            drop_layer!(kb, "chunk-test")
            close(kb)
        end
    end
end

@zset "projects and tasks" begin
    kb = open_kb(temp_config())
    # Run for one person, Rowan: their account, which work and questions go to.
    R = K.owner(kb).email
    me, bot = K.person("Rowan"; id = R), K.agent("Claude for Rowan"; id = R)
    root = mktempdir()
    id = K.add_codebase!(kb, root; name = "demo")
    @test K.create_project!(kb, "Demo"; key = "dm", codebase = id, by = me) == "DM"
    @test_throws ErrorException K.create_project!(kb, "Again"; key = "DM", by = me)
    @test_throws ErrorException K.create_project!(kb, "Bad"; key = "9x", by = me)
    # An agent working in the codebase's directory, or below it, finds its project.
    @test [p.key for p in K.projects(kb; path = joinpath(root, "src"))] == ["DM"] && isempty(K.projects(kb; path = tempdir()))
    # Linked to a codebase later, or unlinked, by an agent too; only to a codebase.
    K.project_codebase!(kb, "DM", id; remove = true, by = bot)
    @test isempty(K.projects(kb; path = root)) && only(K.projects(kb)).codebase == ""
    @test_throws "No codebase" K.project_codebase!(kb, "DM", "code-missing"; by = bot)
    @test_throws "No codebase" K.create_project!(kb, "Paper"; key = "PP", codebase = "2402.00785", by = me)
    K.project_codebase!(kb, "DM", id; by = bot)
    @test [p.key for p in K.projects(kb; path = root)] == ["DM"]
    @test_throws "Only a person" K.update_project!(kb, "DM"; name = "Mine", by = bot)
    K.create_milestone!(kb, "DM", "First"; due = "2026-11-01")
    @test_throws ErrorException K.create_milestone!(kb, "DM", "Bad date"; due = "soon")
    # Changed after it is made: its date, description and name; what is not given stays.
    K.create_project!(kb, "Milestones"; key = "ME", by = me)
    K.create_milestone!(kb, "ME", "Kept")
    K.create_milestone!(kb, "ME", "Later"; description = "After the first.")
    @test K.update_milestone!(kb, "ME", "Later"; due = "2026-12-01") == "Later"
    @test K.update_milestone!(kb, "ME", "Later"; rename = "Second pass") == "Second pass"
    m = only(filter(x -> x.name == "Second pass", K.milestones(kb, "ME")))
    @test (m.due, m.description) == ("2026-12-01", "After the first.")
    K.update_milestone!(kb, "ME", "Second pass"; due = "")
    @test only(filter(x -> x.name == "Second pass", K.milestones(kb, "ME"))).due == ""
    @test_throws "already has a milestone Kept" K.update_milestone!(kb, "ME", "Second pass"; rename = "Kept")
    @test_throws "YYYY-MM-DD" K.update_milestone!(kb, "ME", "Second pass"; due = "soon")
    @test_throws "No milestone Nowhere" K.update_milestone!(kb, "ME", "Nowhere"; due = "2026-12-01")
    K.update_milestone!(kb, "ME", "Second pass"; start = "2026-11-15")
    @test only(filter(x -> x.name == "Second pass", K.milestones(kb, "ME"))).start == "2026-11-15"
    K.update_milestone!(kb, "ME", "Second pass"; rename = "Later")

    # An agent's plan, with its subtasks, waits in Proposed; only a person moves it on, and they go with it.
    ref = K.create_task!(kb, "DM", "Plan the work"; body = "1. a\n2. b", milestone = "First", subtasks = ["Step one", "Step two"], status = "ready", by = bot)
    @test ref == "DM-1" && all(t -> t.status == "proposed", K.tasks(kb; project = "DM"))
    @test_throws ErrorException K.update_task!(kb, ref; status = "in_progress", by = bot)
    K.update_task!(kb, "dm-1"; status = "ready", by = me)
    @test [(t.ref, t.status) for t in K.tasks(kb; project = "DM")] == [("DM-1", "ready"), ("DM-2", "ready"), ("DM-3", "ready")]
    K.update_task!(kb, "DM-1"; status = "in_progress", by = bot)                # approved: the agent moves it along
    @test_throws ErrorException K.update_task!(kb, "DM-1"; status = "proposed", by = bot)
    # Commits against tasks: read from the linked codebase's repository on every branch, by their trailers.
    @test K.commit_tasks("Fix it\n\nWhy.\n\nTasks: DM-1, dm-2 NOPE\nTask: DM-3") == ["DM-1", "DM-2", "DM-3"]
    @test K.commit_tasks("Draw the legend\n\nFixes DM-4 and DM-5, part of DM-1. Unlike DM-9, which was about colour.") ==
          ["DM-4", "DM-5", "DM-1"]                                               # said to be done, not only mentioned
    @test K.commit_tasks("Closed: dm-7; resolves DM-8 & DM-6") == ["DM-7", "DM-8", "DM-6"] && isempty(K.commit_tasks("See DM-3"))
    @test K.commit_tasks("Add the scan\n\nRefs: DM-5, DM-3") == ["DM-5", "DM-3"] && isempty(K.commit_tasks("Refs DM-5 in passing"))
    @test K.commit_relations("Draw it\n\nRefs: DM-5\n\nFixes DM-5 and DM-4, unlike DM-9 on x86-64") ==
          ["DM-5" => "finishes", "DM-4" => "finishes", "DM-9" => "mentions"]  # the strongest, and only task-like mentions
    @test K.iso(K.parse_iso("2026-10-04T14:03:11-07:00")) == "2026-10-04T21:03:11Z" && K.iso(K.parse_iso("2026-10-04T14:03:11Z")) == "2026-10-04T14:03:11Z"
    @test K.read_commits!(kb, id) == 0                                          # not a repository yet
    gitc(args...) = run(pipeline(`git -C $root -c user.name=Ada -c user.email=ada@x.org -c commit.gpgsign=false $args`; stdout = devnull, stderr = devnull))
    gitc("init", "-q", "-b", "main")
    write(joinpath(root, "a.jl"), "f() = 1\n"); gitc("add", "a.jl"); gitc("commit", "-q", "-m", "Add f\n\nTasks: DM-2")
    write(joinpath(root, "b.jl"), "g() = 2\n"); gitc("add", "b.jl"); gitc("commit", "-q", "-m", "Add g, for nothing")
    @test K.read_commits!(kb, id) == 2 && K.read_commits!(kb, id) == 0          # every commit, once
    gitc("checkout", "-q", "-b", "side")
    write(joinpath(root, "a.jl"), "f() = 1\nh() = 3\n"); gitc("commit", "-q", "-am", "Add h\n\nTasks: DM-1, NOPE-9")
    gitc("checkout", "-q", "main")
    @test K.read_all_commits!(kb) == 1                                          # the side branch's commit too
    K.execute!(kb, "UPDATE kv SET value = '1' WHERE key = ?", ("commit_reader:$id",))  # an older reader read it
    @test K.read_all_commits!(kb) == 3 && K.read_all_commits!(kb) == 0          # so they are read again, once
    cs = K.task(kb, "DM-1").commits                                             # its own and its subtasks', oldest first
    @test [(c.subject, c.task, c.ref) for c in cs] == [("Add f", "DM-2", "main"), ("Add h", "DM-1", "side")]
    @test cs[2].files == [Dict("path" => "a.jl", "added" => 1, "removed" => 0)] && cs[2].author == "Ada" && endswith(cs[2].at, "Z")
    @test [c.subject for c in K.task(kb, "DM-2").commits] == ["Add f"]
    @test occursin("+h() = 3", K.task_diff(kb, "DM-1")) && occursin("Add f", K.task_diff(kb, "DM-1")) && K.task_diff(kb, "DM-3") == ""
    @test occursin("## Commits", K.format_task(K.task(kb, "DM-1")))
    @test K.remote_url(root) == ""
    gitc("remote", "add", "origin", "git@github.com:ada/demo.jl.git"); empty!(K.REMOTE_URLS)
    @test K.commit_url(root, "abc") == "https://github.com/ada/demo.jl/commit/abc"
    # A file's work: the tasks whose commits changed it; the project's commits in its review.
    @test Set(w.ref for w in K.file_work(kb, id, "a.jl")) == Set(["DM-1", "DM-2"]) && isempty(K.file_work(kb, id, "b.jl"))
    @test K.project_review(kb, "DM")["stats"]["commits"] == 2 && sum(b -> b["commits"], K.project_review(kb, "DM")["buckets"]) == 2
    # The codebase's activity: every commit, those naming tasks among them.
    act = K.code_activity(kb, "DM"; days = 30)
    @test act["totals"]["commits"] == 3 && act["totals"]["with_tasks"] == 2 && act["totals"]["added"] == 3 && act["totals"]["removed"] == 0
    @test act["totals"]["files"] == 2 && only(act["authors"])["name"] == "Ada" && only(act["authors"])["commits"] == 3 && act["step"] == "day"
    @test sum(b -> b["commits"], act["buckets"]) == 3 && sum(d -> d["commits"], act["calendar"]) == 3
    @test K.code_activity(kb, "DM")["totals"]["commits"] == 3
    # @code references: files and definitions of the project's codebase, suggested and linked there.
    @test [(r.kind, r.target) for r in K.at_references("See @code:src/a.jl#f!, and @code:docs/x.md.")] ==
          [("code", "src/a.jl#f!"), ("code", "docs/x.md")]
    K.parse_code!(kb, id)
    @test any(m -> m.target == "b.jl" && m.detail == "file", K.code_reference_matches(kb, id, "b.j"))
    @test first(K.code_reference_matches(kb, id, "g")).target == "b.jl#g" && first(K.code_reference_matches(kb, id, "g")).detail == "b.jl:1"
    picked = K.at_reference_matches(kb, "code:a"; project = "DM")
    @test !isempty(picked) && all(m -> m.kind == "code", picked) && isempty(K.at_reference_matches(kb, "code:a"))
    K.link_at_references!(kb, "DM-1", "Changed @code:b.jl#g"; by = me)            # as a note would, without one
    @test ("code", "$id:b.jl#g") in [(l.kind, l.target) for l in K.task(kb, "DM-1").links]
    # A commit read as it comes that finishes a task in progress moves it to review; not one read again
    # from the start, not one older than the task's last move, and not a task in another column.
    K.update_task!(kb, "DM-2"; status = "in_progress", by = bot)
    gitd(date, args...) = run(pipeline(addenv(`git -C $root -c user.name=Ada -c user.email=ada@x.org -c commit.gpgsign=false $args`,
                                              "GIT_AUTHOR_DATE" => date, "GIT_COMMITTER_DATE" => date); stdout = devnull, stderr = devnull))
    K.execute!(kb, "UPDATE kv SET value = '1' WHERE key = ?", ("commit_reader:$id",))
    write(joinpath(root, "c.jl"), "c() = 1\n"); gitc("add", "c.jl"); gitc("commit", "-q", "-m", "Add c\n\nFixes DM-2")
    K.read_all_commits!(kb)                                                      # read again from the start
    @test K.task(kb, "DM-2").status == "in_progress"
    write(joinpath(root, "c.jl"), "c() = 2\n"); gitd("2026-01-01T00:00:00Z", "commit", "-q", "-am", "Change c\n\nFinishes DM-2")
    K.read_all_commits!(kb)                                                      # made before DM-2 was last moved
    @test K.task(kb, "DM-2").status == "in_progress"
    write(joinpath(root, "c.jl"), "c() = 3\n"); gitc("commit", "-q", "-am", "Settle c\n\nCloses DM-2, fixes DM-3. Unlike DM-1, keeps the cache.")
    K.read_all_commits!(kb)
    t2 = K.task(kb, "DM-2")
    @test t2.status == "review" && any(e -> e.kind == "progress" && occursin("says it finishes this", e.text), t2.activity)
    @test K.task(kb, "DM-3").status == "ready"                                  # not in progress: left
    @test [c.subject for c in K.task(kb, "DM-1").mentions] == ["Settle c"] && !any(c -> c.subject == "Settle c" && c.task == "DM-1", K.task(kb, "DM-1").commits)
    # A person's task starts where they put it; ordering within a column; blocking; notes and links.
    K.create_task!(kb, "DM", "Read the papers"; by = me)
    K.create_task!(kb, "DM", "Write it up"; by = me)
    K.update_task!(kb, "DM-5"; before = "DM-4", by = me)
    @test [t.ref for t in K.tasks(kb; project = "DM", status = "backlog", top = true)] == ["DM-5", "DM-4"]
    K.update_task!(kb, "DM-4"; blocked = "Waiting for the PDFs", by = me)
    K.link_task!(kb, "DM-2", "blocks", "dm-1"; by = bot)
    K.link_task!(kb, "DM-1", "paper", "2402.00785"; by = bot)
    @test_throws K.Refusal K.link_task!(kb, "DM-1", "task", "DM-99"; by = bot)
    K.note_task!(kb, "DM-1", "Started on step one"; kind = "progress", by = bot)
    K.update_task!(kb, "DM-2"; status = "done", by = bot)
    t = K.task(kb, "DM-1")
    @test t.status == "in_progress" && (t.subtasks, t.subtasks_done) == (2, 1) && t.blocked_by == ["DM-2"] && t.milestone == "First"
    @test [(a.who, a.kind) for a in t.activity] == [("Claude for Rowan", "created"), ("Rowan", "status"), ("Rowan", "edit"),   # approved: given to the agents
                                                   ("Claude for Rowan", "status"), ("Claude for Rowan", "link"), ("Claude for Rowan", "progress")]
    @test K.task(kb, "DM-4").blocked == "Waiting for the PDFs"
    @test Base.structdiff(only(K.milestones(kb, "DM")), (; created_at = "")) ==
          (; name = "First", description = "", start = "", due = "2026-11-01", closed = false, closed_at = "", done = 0, total = 1, active = false)
    @test [p.open for p in K.projects(kb) if p.key == "DM"] == [3]                 # subtasks are not counted
    # Approving a plan approves the tasks under it at every depth.
    K.create_project!(kb, "Nested"; key = "NE", by = me)
    top = K.create_task!(kb, "NE", "Top"; subtasks = ["Middle"], by = bot)                   # NE-1, with NE-2
    deep = K.create_task!(kb, "NE", "Bottom"; parent = "NE-2", by = bot)                     # NE-3, under NE-2
    K.update_task!(kb, top; status = "ready", by = me)
    @test K.task(kb, "NE-2").status == "ready" && K.task(kb, deep).status == "ready"
    # Moving tasks into and out of other tasks; never under one of their own.
    K.update_task!(kb, deep; parent = "", by = me)
    @test K.task(kb, deep).parent == "" && K.task(kb, "NE-2").subtasks == 0
    K.update_task!(kb, deep; parent = "NE-1", by = me)
    @test K.task(kb, deep).parent == "NE-1" && K.task(kb, "NE-1").subtasks == 2
    @test_throws ErrorException K.update_task!(kb, "NE-1"; parent = "NE-2", by = me)          # NE-2 is part of NE-1
    @test_throws ErrorException K.update_task!(kb, "NE-1"; parent = "DM-1", by = me)          # another project
    # A person's task is theirs; its subtasks assigned to an agent are the agent's to take.
    K.update_task!(kb, "NE-1"; status = "in_progress", assignee = "Rowan", by = me)
    K.update_task!(kb, "NE-2"; status = "ready", assignee = "Rowan", by = me)
    K.update_task!(kb, deep; status = "ready", assignee = K.AGENT_ASSIGNEE, by = me)
    @test K.next_task(kb, "NE") == deep
    # What waits on a person: whole plans to approve once, a subtask proposed under an approved task,
    # tasks in Review, and their own open tasks.
    K.create_task!(kb, "NE", "Proposed under an approved task"; parent = "NE-1", by = bot)          # NE-4
    K.update_task!(kb, "NE-2"; status = "review", by = me)
    w = K.waiting(kb; me = R)
    @test "NE-4" in [t.ref for t in w.proposed] && !any(t -> t.parent == "DM-6", w.proposed)       # DM-6's subtasks come with it
    @test [t.ref for t in w.review] == ["NE-2"] && [t.ref for t in w.mine] == ["NE-1", "NE-2"]
    @test isempty(K.waiting(kb).mine)
    # An agent's question goes to the task's assignee and waits on them until they reply to it: a
    # comment that is not a reply, or an agent's progress, answers nothing.
    q1 = K.note_task!(kb, "NE-1", "Should the bottom task stay under NE-1?"; kind = "question", by = bot)
    asked_of(who) = [(t.ref, t.question, t.asker) for t in K.waiting(kb; me = who).questions]
    @test asked_of(R) == [("NE-1", "Should the bottom task stay under NE-1?", "Claude for Rowan")]
    @test isempty(asked_of("Bea")) && isempty(K.waiting(kb).questions)
    progress = K.note_task!(kb, "NE-1", "Still checking"; kind = "progress", by = bot)
    K.note_task!(kb, "NE-1", "Looking at it."; by = me)
    @test length(asked_of(R)) == 1
    @test_throws "a reply is to a question" K.note_task!(kb, "NE-1", "Seen"; by = me, reply_to = progress)
    @test_throws "A reply is a comment" K.note_task!(kb, "NE-1", "Done"; kind = "progress", by = bot, reply_to = q1)
    @test_throws "Only a question" K.note_task!(kb, "NE-1", "Hello"; by = me, to = "agents")
    K.note_task!(kb, "NE-1", "Yes, keep it there."; by = me, reply_to = q1)
    @test isempty(asked_of(R))
    # An agent waiting for people (task_wait) is told what answers its question.
    @test occursin("Rowan answered note $q1: Yes, keep it there.", K.people_events_text(K.people_events(kb, "NE", q1)))
    @test occursin("asked Rowan (answered): Should", K.format_task(K.task(kb, "NE-1")))
    @test_throws ErrorException K.note_task!(kb, "NE-1", "?"; kind = "shout", by = bot)
    # A question asked back goes to whoever asked the first, which waits on its answer meanwhile.
    q2 = K.note_task!(kb, "NE-1", "Shall I split it?"; kind = "question", by = bot)
    back = K.note_task!(kb, "NE-1", "Split how?"; kind = "question", by = me, reply_to = q2)
    @test isempty(asked_of(R))
    a = K.asked_of_agents(kb, "NE")
    @test [(t.ref, t.question, t.note) for t in a] == [("NE-1", "Split how?", back)]
    @test occursin("Rowan asked [note $back]: Split how?", K.questions_text(a))
    states() = Dict(e.id => e.state for e in K.task(kb, "NE-1").activity if e.kind == "question")
    @test states()[q2] == "asked back" && states()[back] == "open"
    K.note_task!(kb, "NE-1", "In two, by phase."; by = bot, reply_to = back)
    @test isempty(K.asked_of_agents(kb, "NE")) && asked_of(R) == [("NE-1", "Shall I split it?", "Claude for Rowan")]
    @test states()[q2] == "open" && states()[back] == "answered"
    K.note_task!(kb, "NE-1", "Yes, split it."; by = me, reply_to = q2)
    @test isempty(asked_of(R)) && states()[q2] == "answered"
    # A person's question goes to the agents, shown before the next task, until an agent replies to it.
    w1 = K.note_task!(kb, "NE-2", "Why is this in Review?"; kind = "question", by = me)
    a = K.asked_of_agents(kb, "NE")
    @test [(t.ref, t.question, t.asker) for t in a] == [("NE-2", "Why is this in Review?", "Rowan")]
    @test isempty(asked_of(R)) && isempty(K.asked_of_agents(kb, "DM"))
    @test occursin("asked the agents (waiting for an agent's reply): Why", K.format_task(K.task(kb, "NE-2")))
    @test_throws "Ask someone else" K.note_task!(kb, "NE-2", "Me?"; kind = "question", by = me, to = "Rowan")
    K.note_task!(kb, "NE-2", "Its subtasks are done."; by = bot)                                  # not a reply
    @test length(K.asked_of_agents(kb, "NE")) == 1
    K.note_task!(kb, "NE-2", "Its subtasks are done."; by = bot, reply_to = w1)
    @test isempty(K.asked_of_agents(kb, "NE"))
    # The answer waits on whoever asked until they write on the task again or mark it resolved.
    answered() = [(t.ref, t.question, t.answer, t.answerer) for t in K.waiting(kb; me = R).answered]
    @test answered() == [("NE-2", "Why is this in Review?", "Its subtasks are done.", "Claude for Rowan")]
    @test isempty(K.waiting(kb; me = "Ada").answered) && isempty(K.waiting(kb).answered)
    w2 = K.note_task!(kb, "NE-2", "Which ones?"; kind = "question", by = me)
    @test isempty(answered()) && any(t -> t.ref == "NE-2", K.asked_of_agents(kb, "NE"))
    K.note_task!(kb, "NE-2", "All three."; by = bot, reply_to = w2)
    @test answered() == [("NE-2", "Which ones?", "All three.", "Claude for Rowan")]
    K.resolve_question!(kb, "NE-2", w2; by = me)
    @test isempty(answered())
    @test_throws "No open question" K.resolve_question!(kb, "NE-2", w2; by = me)
    # A question with no one assigned goes to anyone; resolved, or on a task that is done, it waits no
    # more. An agent resolves only its own.
    qt = K.create_task!(kb, "NE", "Ask about it"; status = "ready", by = me)
    mesh = K.note_task!(kb, qt, "Which mesh?"; kind = "question", by = bot)
    asking() = [t.ref for t in K.waiting(kb).questions]
    @test qt in asking() && qt in [t.ref for t in K.waiting(kb; me = "Bea").questions]
    # It waits on the person the agent works for too (run for one person, the only one there is),
    # as a question to answer rather than one they asked.
    rowan = K.waiting(kb; me = R)
    @test qt in [t.ref for t in rowan.questions] && !(qt in [t.ref for t in rowan.asked])
    @test_throws "only its own" K.resolve_question!(kb, qt, mesh; by = K.agent("Claude for Bea"))
    K.resolve_question!(kb, qt, mesh; by = me)
    @test !(qt in asking())
    K.note_task!(kb, qt, "And the boundary?"; kind = "question", by = bot)
    @test qt in asking()
    K.update_task!(kb, qt; status = "done", by = me)
    @test !(qt in asking())
    K.delete_task!(kb, qt; by = me)
    @test occursin("asked the agents (resolved): Which ones?", K.format_task(K.task(kb, "NE-2")))
    # @-references: read from the prose (not code), each once, and shown to agents plainly.
    text = "See @NE-1 and @arXiv:2402.00785, with @[Dana Iles](author:iles|d), `@NE-2` and @NE-1 again."
    @test [(r.kind, r.target, r.label) for r in K.at_references(text)] ==
          [("task", "NE-1", "NE-1"), ("paper", "2402.00785", "2402.00785"), ("author", "iles|d", "Dana Iles")]
    @test isempty(K.at_references("mail me@NE-1.org, or see ```\n@NE-1\n```"))
    # An uploaded paper, short or labelled.
    @test [(r.kind, r.target) for r in K.at_references("From @doc-5f13926ae1, and @[Tori](paper:doc-0123456789).")] ==
          [("paper", "doc-5f13926ae1"), ("paper", "doc-0123456789")]
    @test K.plain_at_references("@[Tori](paper:doc-0123456789)") == "@doc-0123456789 (Tori)"
    @test K.plain_at_references("ask @[Rowan](person:rowan@x.org) about @[NE-1](task:NE-1), not `@[x](task:NE-9)`") ==
          "ask @Rowan (person rowan@x.org) about @NE-1, not `@[x](task:NE-9)`"
    # Each becomes a link of the task, once: not a task that does not exist, nor the task itself.
    K.note_task!(kb, "NE-2", "Builds on @NE-1, see @arXiv:2402.00785; not @NE-999 or @NE-2."; by = me)
    linked() = [(l.kind, l.target) for l in K.task(kb, "NE-2").links]
    @test ("task", "NE-1") in linked() && ("paper", "2402.00785") in linked() && !any(l -> l[2] in ("NE-999", "NE-2"), linked())
    n = length(linked())
    K.note_task!(kb, "NE-2", "Again @NE-1"; by = bot)
    @test length(linked()) == n
    made = K.create_task!(kb, "NE", "Follows @NE-1"; body = "Ask @[Rowan](person:Rowan).", by = me)
    @test Set((l.kind, l.target, l.label) for l in K.task(kb, made).links) == Set([("task", "NE-1", ""), ("person", "Rowan", "")])
    # Editing a note: its author, or a person for an agent's; the earlier text kept, links and search following.
    note = K.note_task!(kb, "NE-2", "Checked the stochastic runs"; kind = "progress", by = bot)
    K.execute!(kb, "UPDATE task_events SET at = ? WHERE id = ?", ("2026-01-07T23:55:04Z", note))
    @test K.edit_note!(kb, "NE-2", note, "Checked the deterministic runs against @arXiv:2501.00001"; by = bot) == note
    edited = only(e for e in K.task(kb, "NE-2").activity if e.id == note)
    @test edited.text == "Checked the deterministic runs against @arXiv:2501.00001" && !isempty(edited.edited_at) && edited.kind == "progress"
    @test [h.text for h in K.note_history(kb, note)] == ["Checked the stochastic runs"] && only(K.note_history(kb, note)).who == bot.name
    @test ("paper", "2501.00001") in linked()
    nomeaning(kb, text) = Tuple{Int,String}[]
    @test any(t -> t.ref == "NE-2", K.search_tasks(kb, "deterministic"; meaning = nomeaning)) &&
          !any(t -> t.ref == "NE-2", K.search_tasks(kb, "stochastic"; meaning = nomeaning))
    K.edit_note!(kb, "NE-2", note, "Checked the deterministic runs"; by = me, maintainer = true)   # a maintainer corrects any agent's
    @test length(K.note_history(kb, note)) == 2
    # A person corrects the notes of agents working for them; another's, only as a maintainer.
    rowans = K.note_task!(kb, "NE-2", "Ran the deterministic case"; kind = "progress", by = K.agent("Claude for Rowan"; id = R))
    @test K.edit_note!(kb, "NE-2", rowans, "Ran the deterministic case twice"; by = me) == rowans
    @test_throws "agents working for them" K.edit_note!(kb, "NE-2", rowans, "Changed"; by = K.person("Bea"))
    beas = K.note_task!(kb, "NE-2", "Bea's agent's progress"; kind = "progress", by = K.agent("Claude for Bea"; id = "bea@x.org"))
    @test_throws "agents working for them" K.edit_note!(kb, "NE-2", beas, "Changed"; by = me)
    @test K.edit_note!(kb, "NE-2", rowans, "Ran the deterministic case, twice"; by = K.person("Bea"), maintainer = true) == rowans
    latest_edit = last(K.note_history(kb, note)).at
    @test occursin("$(edited.at) $(edited.who) (agent) [note $note, edited $latest_edit]: reported: Checked the deterministic runs", K.format_task(K.task(kb, "NE-2")))
    mine = K.note_task!(kb, "NE-2", "My own words"; by = me)
    @test_throws "An agent edits only its own" K.edit_note!(kb, "NE-2", mine, "Changed"; by = bot)
    @test_throws "their own notes" K.edit_note!(kb, "NE-2", mine, "Changed"; by = K.person("Bea"))
    @test_throws "A note needs text" K.edit_note!(kb, "NE-2", mine, "  "; by = me)
    @test_throws "No note" K.edit_note!(kb, "NE-1", mine, "Elsewhere"; by = me)
    status = first(e.id for e in K.task(kb, "NE-2").activity if e.kind == "status")
    @test_throws "Only comments" K.edit_note!(kb, "NE-2", status, "Moved"; by = me)
    # Removing a note: by whoever may edit it; it goes from the activity and search, its replies stay,
    # and the activity keeps that it was removed.
    asked = K.note_task!(kb, "NE-2", "Which seed did the stochastic runs use?"; kind = "question", by = me)
    reply = K.note_task!(kb, "NE-2", "Seed 7."; kind = "comment", reply_to = asked, by = bot)
    @test_throws "An agent removes only its own" K.remove_note!(kb, "NE-2", asked; by = bot)
    @test_throws "their own notes" K.remove_note!(kb, "NE-2", asked; by = K.person("Bea"))
    @test_throws "Only comments" K.remove_note!(kb, "NE-2", status; by = me)
    K.remove_note!(kb, "NE-2", asked; by = me)
    act = K.task(kb, "NE-2").activity
    @test !any(e -> e.id == asked, act) && any(e -> e.id == reply, act) && last(act).kind == "removed" && last(act).detail["kind"] == "question"
    @test occursin("removed a question (note $asked)", K.format_task(K.task(kb, "NE-2")))
    @test !any(t -> t.ref == "NE-2", K.search_tasks(kb, "seed did"; meaning = nomeaning))
    @test_throws "No note" K.remove_note!(kb, "NE-2", asked; by = me)
    # An edited question stays the question it was.
    asked = K.note_task!(kb, "NE-2", "Which runs?"; kind = "question", by = bot)
    K.edit_note!(kb, "NE-2", asked, "Which runs, deterministic or stochastic?"; by = bot)
    @test only(e for e in K.task(kb, "NE-2").activity if e.id == asked).kind == "question"
    K.note_task!(kb, "NE-2", "Deterministic."; by = me)
    @test !any(e -> e.kind == "link", K.task(kb, made).activity)                 # the text shows them
    K.update_task!(kb, made; body = "Read @[Dana Iles](author:iles|d).", by = me)
    @test ("author", "iles|d", "Dana Iles") in [(l.kind, l.target, l.label) for l in K.task(kb, made).links]
    @test occursin("Read @Dana Iles (author iles|d).", K.format_task(K.task(kb, made)))
    # What the picker offers for what is typed.
    @test ("task", "NE-1") in [(m.kind, m.target) for m in K.at_reference_matches(kb, "ne-1")]
    @test all(m -> m.kind in K.AT_REFERENCE_KINDS, K.at_reference_matches(kb, ""))
    K.delete_task!(kb, made; by = me)
    # Deleting a task takes its subtasks, their links and other tasks' links to them; numbers are not reused.
    gone = K.create_task!(kb, "NE", "Short-lived"; parent = "NE-1", subtasks = ["Under it"], by = me)
    K.link_task!(kb, "NE-2", "blocks", K.task(kb, gone).subtasks_list[1].ref; by = me)
    K.link_task!(kb, gone, "paper", "2402.00785"; by = me)
    @test K.delete_task!(kb, gone; by = me) == 2
    @test_throws K.Refusal K.task(kb, gone)
    @test !any(l -> l.kind == "blocks", K.task(kb, "NE-2").links)
    @test K.task(kb, "NE-1").activity[end].kind == "deleted" && K.task(kb, "NE-1").activity[end].text == gone
    @test K.create_task!(kb, "NE", "After"; by = me) != gone
    # Done tasks leave the board for the archive, with their subtasks, and can come back.
    arch = K.create_task!(kb, "NE", "Finished"; status = "done", subtasks = ["Its part"], by = me)
    @test_throws ErrorException K.archive_task!(kb, "NE-2"; by = me)                            # not done
    @test K.archive_done!(kb, "NE"; by = me) == 1
    @test !any(t -> t.ref == arch, K.tasks(kb; project = "NE", limit = 1000)) && K.next_task(kb, "NE") !== arch
    @test [t.ref for t in K.tasks(kb; project = "NE", archived = true, top = true)] == [arch]
    @test !isempty(K.task(kb, arch).archived_at) && !isempty(K.task(kb, K.task(kb, arch).subtasks_list[1].ref).archived_at)
    K.archive_task!(kb, arch; undo = true, by = me)
    @test isempty(K.task(kb, arch).archived_at) && any(t -> t.ref == arch, K.tasks(kb; project = "NE", status = "done"))
    @test [e.kind for e in K.task(kb, arch).activity][end-1:end] == ["archived", "unarchived"]
    # ASAP work is taken before anything else, in the order it was marked so; it stops being ASAP
    # when its priority changes. Priorities are named or numbered.
    first_asap = K.create_task!(kb, "NE", "Urgent, asked first"; status = "ready", priority = 0, by = me)
    later_asap = K.create_task!(kb, "NE", "Urgent, asked later"; status = "ready", by = me)
    sleep(1.1)
    K.update_task!(kb, later_asap; priority = 0, by = me)
    @test K.next_task(kb, "NE") == first_asap && !isempty(K.task(kb, later_asap).asap_at)
    K.update_task!(kb, first_asap; priority = 1, by = me)
    @test K.next_task(kb, "NE") == later_asap && isempty(K.task(kb, first_asap).asap_at)
    @test (K.parse_priority("ASAP"), K.parse_priority("high"), K.parse_priority("3"), K.parse_priority(" ")) == (0, 1, 3, nothing)
    @test_throws "asap, high, normal or low" K.parse_priority("urgent")
    K.delete_task!(kb, first_asap; by = me); K.delete_task!(kb, later_asap; by = me)
    # Searching the tasks: words in titles, plans and what is said on them, with filters; the last
    # word as a prefix; references first; the index following edits, notes and deletions.
    sx = K.create_task!(kb, "NE", "Calibrate the bolometer array"; body = "Use the reference lamp.", by = me)
    K.note_task!(kb, sx, "The lamp drifts above forty kelvin"; by = bot)
    ref_of(hits) = [h.ref for h in hits]
    @test first(ref_of(K.search_tasks(kb, "bolometer"))) == sx
    @test first(K.search_tasks(kb, "bolometer")).matches[1].field == "title"
    hit = only(h for h in K.search_tasks(kb, "drifts kelvin") if h.ref == sx)
    @test hit.matches[1].field == "note" && hit.matches[1].who == "Claude for Rowan" && occursin("\x01drifts\x02", hit.matches[1].snippet)
    @test sx in ref_of(K.search_tasks(kb, "calib"))                                     # a prefix while typing
    @test !(sx in ref_of(K.search_tasks(kb, "calib ")))                                 # a whole word once a space follows
    @test sx in ref_of(K.search_tasks(kb, "\"reference lamp\""))
    @test !(sx in ref_of(K.search_tasks(kb, "\"lamp reference\"")))
    @test sx in ref_of(K.search_tasks(kb, "lamp status:backlog")) && isempty(K.search_tasks(kb, "lamp status:done"))
    @test sx in ref_of(K.search_tasks(kb, "is:open project:NE"; limit = 500)) && first(ref_of(K.search_tasks(kb, "$sx lamp"))) == sx
    n = split(sx, '-')[2]                                                               # its number alone, in its project
    @test first(ref_of(K.search_tasks(kb, n; project = "NE", meaning = nomeaning))) == sx
    @test first(ref_of(K.search_tasks(kb, "#$n project:NE"; meaning = nomeaning))) == sx
    @test !(sx in ref_of(K.search_tasks(kb, n; meaning = nomeaning)))                  # not across projects
    @test isempty(K.search_tasks(kb, "lamp project:DM")) && isempty(K.search_tasks(kb, "\"unbalanced"))
    K.update_task!(kb, sx; title = "Calibrate the spectrometer", by = me)
    @test isempty(K.search_tasks(kb, "bolometer")) && sx in ref_of(K.search_tasks(kb, "spectrometer"))
    K.delete_task!(kb, sx; by = me)
    @test isempty(K.search_tasks(kb, "spectrometer")) && isempty(K.search_tasks(kb, "drifts"))
    # By meaning as well: a task found only for what it is about shows the text that was nearest,
    # and one found both ways ranks above one found by its words alone.
    mx = K.create_task!(kb, "NE", "Install the cryostat"; by = me)
    K.note_task!(kb, mx, "Cooling takes two days"; by = bot)
    ev = K.task(kb, mx).activity[end].id
    nearest(kb, text) = [(K.task_ref(kb, mx), "e:$ev")]
    hits = K.search_tasks(kb, "refrigeration schedule"; meaning = nearest)
    @test [h.ref for h in hits] == [mx] && hits[1].matches[1].field == "note" && hits[1].matches[1].snippet == "Cooling takes two days"
    other = K.create_task!(kb, "NE", "Order the cryostat cables"; by = me)
    @test [h.ref for h in K.search_tasks(kb, "cryostat"; meaning = nearest)][1:2] == [mx, other]
    @test Set(h.ref for h in K.search_tasks(kb, "cryostat"; meaning = (kb, t) -> Tuple{Int,String}[])) == Set([mx, other])
    docs = K.task_documents(kb)
    @test docs["t:$(K.task_ref(kb, mx))"][2] == "Install the cryostat" && docs["e:$ev"] == (K.task_ref(kb, mx), "Cooling takes two days")
    @test K.point_id("t:5") == K.TASK_POINT + 5 && K.point_id("e:7") == 7
    K.delete_task!(kb, mx; by = me); K.delete_task!(kb, other; by = me)
    # A declined plan leaves the board with its subtasks, is kept among the declined (not the archive)
    # with the reason, and can come back to Proposed. Only a person declines, and only a proposal.
    plan = K.create_task!(kb, "NE", "Not now"; subtasks = ["Its step"], by = bot)
    @test_throws "Only a person" K.decline_task!(kb, plan; by = bot)
    @test_throws "Only a proposed plan" K.decline_task!(kb, arch; by = me)
    K.decline_task!(kb, plan; reason = "Out of scope", by = me)
    @test !any(t -> t.ref == plan, K.tasks(kb; project = "NE", limit = 1000)) && !any(t -> t.ref == plan, K.waiting(kb).proposed)
    @test [t.ref for t in K.tasks(kb; project = "NE", declined = true, top = true)] == [plan]
    @test !any(t -> t.ref == plan, K.tasks(kb; project = "NE", archived = true))
    @test !isempty(K.task(kb, K.task(kb, plan).subtasks_list[1].ref).declined_at)
    @test occursin("declined it: Out of scope", K.format_task(K.task(kb, plan)))
    K.decline_task!(kb, plan; undo = true, by = me)
    @test K.task(kb, plan).status == "proposed" && any(t -> t.ref == plan, K.tasks(kb; project = "NE"))
    K.delete_task!(kb, plan; by = me)
    # A knowledge base open in this process is brought up to the code's schema (as when code is
    # applied in a running service).
    # A snapshot of the database is kept first.
    push!(K.MIGRATIONS, ["CREATE TABLE migrate_open_check (x INTEGER)"])            # a migration that arrives with code
    K._KB[] = kb
    was = kb.config
    kb.config = K.with_config(kb.config; backup = K.BackupConfig(dir = mktempdir()))
    try
        K.migrate_open!()
        @test K.scalar(kb, "SELECT value FROM kv WHERE key = 'schema_version'") == string(K.schema_version())
        @test !isempty(K.query(kb, "SELECT name FROM sqlite_master WHERE name = 'migrate_open_check'"))
        kept = only(K.backups(kb.config))
        @test kept.kept && kept.name == "before-schema-$(K.schema_version())" && kept.schema == K.schema_version() - 1
    finally
        kb.config = was
        K._KB[] = nothing
        pop!(K.MIGRATIONS)
        K.execute!(kb, "DROP TABLE migrate_open_check")
        K.execute!(kb, "UPDATE kv SET value = ? WHERE key = 'schema_version'", (string(K.schema_version()),))
    end
    # A migration defined again (Revise evaluating an edited one) replaces it rather than adding one;
    # one defined early waits for those below it, and nothing is migrated while one is missing.
    n = K.schema_version()
    kept = copy(K.MIGRATIONS[n])
    @test K.migration!(n, ["SELECT 1"]) == n && K.schema_version() == n && K.MIGRATIONS[n] == ["SELECT 1"]
    K.migration!(n, kept)
    @test K.MIGRATIONS[n] == kept
    K.migration!(n + 2, ["SELECT 2"])
    @test K.schema_version() == n
    @test_throws "Migration $(n + 1) is missing" K.migrate!(kb)
    K.migration!(n + 1, ["SELECT 1"])
    @test K.schema_version() == n + 2 && K.MIGRATIONS[n + 2] == ["SELECT 2"]
    pop!(K.MIGRATIONS); pop!(K.MIGRATIONS)
    @test K.schema_version() == n
    # Each migration is defined in one place: a second definition of a number would replace the first.
    src = joinpath(pkgdir(K), "src")
    defined = [parse(Int, m[1]) for f in readdir(src; join = true) if endswith(f, ".jl")
               for m in eachmatch(r"^migration!\((\d+),"m, read(f, String))]
    @test allunique(defined) && sort(defined) == 1:n
    # Pages follow changes: a wait answers at once when it is behind, wakes on the next change, and
    # gives up after its timeout.
    v = K.TASKS_VERSION[]
    @test K.wait_tasks_changed(v - 1) == v
    waiter = @async K.wait_tasks_changed(v; timeout = 10)
    sleep(0.3); K.note_task!(kb, "NE-1", "A change to wake the page"; by = me)
    @test timedwait(() -> istaskdone(waiter), 5) == :ok && fetch(waiter) > v
    t0 = time(); @test K.wait_tasks_changed(K.TASKS_VERSION[]; timeout = 0.5) == K.TASKS_VERSION[] && time() - t0 >= 0.4
    # New tasks go into the project's active milestone, subtasks into their parent's.
    K.create_milestone!(kb, "NE", "Now"); K.create_milestone!(kb, "NE", "Later")
    K.set_active_milestone!(kb, "NE", "Now")
    @test only(p for p in K.projects(kb) if p.key == "NE").active_milestone == "Now" && any(m -> m.name == "Now" && m.active, K.milestones(kb, "NE"))
    plain = K.create_task!(kb, "NE", "Goes into Now"; by = me)
    given = K.create_task!(kb, "NE", "Goes into Later"; milestone = "Later", subtasks = ["Follows its parent"], by = me)
    @test K.task(kb, plain).milestone == "Now" && K.task(kb, given).milestone == "Later"
    @test K.task(kb, K.task(kb, given).subtasks_list[1].ref).milestone == "Later"
    K.set_active_milestone!(kb, "NE", "")
    @test K.task(kb, K.create_task!(kb, "NE", "No milestone"; by = me)).milestone == ""
    # Marking a milestone done archives its completed tasks, with their subtasks; an unfinished one
    # stays on the board until it is completed. It is no longer the active milestone.
    K.set_active_milestone!(kb, "NE", "Later")
    # A task is done only with everything under it: refused while a subtask is open, unless they go too.
    sub = K.task(kb, given).subtasks_list[1].ref
    deeper = K.create_task!(kb, "NE", "Under the subtask"; parent = sub, by = me)
    @test (K.task(kb, given).subtasks, K.task(kb, given).subtasks_done) == (2, 0)          # every level below it
    @test_throws "has subtasks not done ($sub, $deeper)" K.update_task!(kb, given; status = "done", by = me)
    @test K.task(kb, given).status != "done"
    K.update_task!(kb, given; status = "done", with_subtasks = true, by = me)
    @test K.task(kb, sub).status == "done" && K.task(kb, deeper).status == "done" && K.task(kb, given).subtasks_done == 2
    @test K.task(kb, deeper).activity[end].kind == "status"
    # Only what is done goes under a done task: moving or adding anything else there is refused,
    # while a task done in the same move may go.
    loose = K.create_task!(kb, "NE", "Not done yet"; by = me)
    @test_throws "only what is done goes under a done task" K.update_task!(kb, loose; parent = given, by = me)
    K.update_task!(kb, loose; status = "done", parent = given, by = me)
    @test K.task(kb, loose).parent == given
    # Work added under a finished task sends it back, and a task leaving Done reopens the done tasks
    # above it; agents take work sent back before anything new.
    closed = K.create_task!(kb, "NE", "Closed one"; status = "done", subtasks = ["Its piece"], by = me)
    piece = K.task(kb, closed).subtasks_list[1].ref
    late = K.create_task!(kb, "NE", "Late addition"; parent = closed, status = "ready", assignee = K.AGENT_ASSIGNEE, by = me)
    @test K.task(kb, closed).status == "in_progress" && K.task(kb, closed).sent_back && !K.task(kb, late).sent_back
    K.update_task!(kb, late; status = "done", by = me)
    K.update_task!(kb, closed; status = "done", by = me)
    K.update_task!(kb, piece; status = "in_progress", by = me)
    @test K.task(kb, closed).status == "in_progress"
    K.delete_task!(kb, closed; by = me)
    # Sending work back from review: back to its agent, with the request and what to add.
    rev = K.create_task!(kb, "NE", "Under review"; status = "review", assignee = "agent:Claude", by = me)
    @test_throws "Say what is needed" K.send_back!(kb, rev; request = " ", by = me)
    @test_throws "Only a person" K.send_back!(kb, rev; request = "More", by = bot)
    K.send_back!(kb, rev; request = "Cover the edge cases.", subtasks = ["Empty input", ""], by = me)
    r = K.task(kb, rev)
    @test r.status == "in_progress" && r.assignee == "agent:Claude" && r.sent_back
    @test [(x.title, x.status, x.assignee) for x in r.subtasks_list] == [("Empty input", "ready", "agent:Claude")]
    @test K.next_task(kb, "NE") == rev
    # Not while a task still open blocks it.
    blocker = K.create_task!(kb, "NE", "Blocks the rework"; status = "backlog", by = me)
    K.link_task!(kb, blocker, "blocks", rev; by = me)
    @test K.next_task(kb, "NE") != rev
    K.link_task!(kb, blocker, "blocks", rev; remove = true, by = me)
    K.delete_task!(kb, blocker; by = me)
    @test K.next_task(kb, "NE") == rev
    @test startswith(K.format_task(r), "Sent back from review by Rowan, who wrote:\n> Cover the edge cases.")
    K.update_task!(kb, K.task(kb, rev).subtasks_list[1].ref; status = "done", by = me)
    K.update_task!(kb, rev; status = "review", by = bot)
    @test !K.task(kb, rev).sent_back && K.next_task(kb, "NE") != rev
    fresh = K.create_task!(kb, "NE", "Fresh"; by = me)
    @test_throws "not in review" K.send_back!(kb, fresh; request = "x", by = me)
    K.delete_task!(kb, fresh; by = me)
    K.delete_task!(kb, rev; by = me)
    unfinished = K.create_task!(kb, "NE", "Unfinished in Later"; milestone = "Later", by = me)
    K.finish_milestone!(kb, "NE", "Later"; by = me)
    @test !isempty(K.task(kb, given).archived_at) && !isempty(K.task(kb, K.task(kb, given).subtasks_list[1].ref).archived_at)
    @test isempty(K.task(kb, unfinished).archived_at) && only(p for p in K.projects(kb) if p.key == "NE").active_milestone == ""
    @test only(m for m in K.milestones(kb, "NE") if m.name == "Later").closed
    @test K.task(kb, given).activity[end].who == "Milestone Later"
    K.update_task!(kb, unfinished; status = "done", by = me)
    @test !isempty(K.task(kb, unfinished).archived_at)
    # A milestone's date passing changes nothing.
    K.create_milestone!(kb, "NE", "Past"; due = "2000-01-01")
    past = K.create_task!(kb, "NE", "Done in a past milestone"; milestone = "Past", by = me)
    K.update_task!(kb, past; status = "done", by = me)
    @test isempty(K.task(kb, past).archived_at)
    K.finish_milestone!(kb, "NE", "Later"; reopen = true, by = me)
    # Completing a milestone settles its unfinished tasks as decided: done with what is under them
    # (then archived with the rest), or to the backlog, into another milestone.
    K.create_milestone!(kb, "NE", "Sprint"); K.create_milestone!(kb, "NE", "Next sprint")
    finish_me = K.create_task!(kb, "NE", "Finish me"; milestone = "Sprint", status = "in_progress", subtasks = ["Its part"], by = me)
    carry_me = K.create_task!(kb, "NE", "Carry me over"; milestone = "Sprint", status = "ready", by = me)
    @test_throws "either marked done or moved" K.finish_milestone!(kb, "NE", "Sprint";
        decisions = [(; ref = carry_me, action = "drop", milestone = "")], by = me)
    # Only the project's own tasks: another's is refused as one that is not there, and nothing changes.
    K.create_project!(kb, "Neighbour"; key = "NB", by = me)
    theirs = K.create_task!(kb, "NB", "Theirs"; status = "ready", by = me)
    for ref in (theirs, "NB-999")
        @test_throws "No task $ref in NE" K.finish_milestone!(kb, "NE", "Sprint";
            decisions = [(; ref, action = "done", milestone = "")], by = me)
    end
    @test K.task(kb, theirs).status == "ready" && !only(m for m in K.milestones(kb, "NE") if m.name == "Sprint").closed
    K.finish_milestone!(kb, "NE", "Sprint"; decisions = [(; ref = finish_me, action = "done", milestone = ""),
                                                         (; ref = carry_me, action = "backlog", milestone = "Next sprint")], by = me)
    @test K.task(kb, finish_me).status == "done" && !isempty(K.task(kb, finish_me).archived_at)
    @test K.task(kb, K.task(kb, finish_me).subtasks_list[1].ref).status == "done"
    c = K.task(kb, carry_me)
    @test c.status == "backlog" && c.milestone == "Next sprint" && isempty(c.archived_at)
    # The project's history: milestones done, newest first, with the work finished in them, and other
    # archived work by day; a milestone reopened leaves it.
    h = K.project_history(kb, "NE")
    sprint = only(m for m in h.milestones if m.name == "Sprint")
    @test !isempty(sprint.closed_at) && [t.ref for t in sprint.tasks] == [finish_me]
    @test only(m for m in K.milestones(kb, "NE") if m.name == "Sprint").closed_at == sprint.closed_at
    @test all(a -> all(t -> !isempty(t.archived_at) && startswith(t.archived_at, a.day), a.tasks), h.archived)
    # The review: totals, the columns over time in readable steps, and the milestones' spans.
    rv = K.project_review(kb, "NE")
    @test rv["step"] == "hour" && rv["stats"]["done"] == count(t -> t.status == "done", K.tasks(kb; project = "NE", limit = 5000)) +
          count(t -> t.status == "done", K.tasks(kb; project = "NE", archived = true, limit = 5000))
    last_cols = rv["buckets"][end]["columns"]
    @test sum(values(last_cols)) == rv["stats"]["done"] + rv["stats"]["open"] && last_cols["review"] == rv["stats"]["in_review"]
    @test any(m -> m["name"] == "Sprint" && !isempty(m["closed_at"]), rv["milestones"])
    # One closed before completion times were kept, with no work finished in it, ends where it began,
    # however recently its open work changed.
    K.create_milestone!(kb, "NE", "Shelved")
    shelf = K.create_task!(kb, "NE", "Someday"; milestone = "Shelved", by = me)
    K.execute!(kb, "UPDATE milestones SET closed = 1, closed_at = NULL WHERE name = 'Shelved'")
    K.update_task!(kb, shelf; title = "Someday, maybe", by = me)
    shelved = only(m for m in K.project_review(kb, "NE")["milestones"] if m["name"] == "Shelved")
    @test shelved["closed_at"] == shelved["created_at"]
    K.delete_task!(kb, shelf; by = me)
    later =K.project_review(kb, "NE"; now = K.Dates.now(K.Dates.UTC) + K.Dates.Day(10))
    @test later["step"] == "day" && length(later["buckets"]) in 11:12
    K.finish_milestone!(kb, "NE", "Sprint"; reopen = true, by = me)
    @test !any(m -> m.name == "Sprint", K.project_history(kb, "NE").milestones)
    @test isempty(only(m for m in K.milestones(kb, "NE") if m.name == "Sprint").closed_at)
    @test !only(m for m in K.milestones(kb, "NE") if m.name == "Later").closed
    who = K.people(kb)
    @test any(p -> p.id == K.AGENT_ASSIGNEE && p.agent && p.label == "Claude (agent)", who)
    # An agent by its id or name; one that does not exist is refused, not added to the list. Without
    # accounts, a person is whoever is named.
    @test K.assignee_id(kb, "Claude (agent)") == K.assignee_id(kb, "Claude") == "agent:Claude" && K.assignee_id(kb, "rowan") == R
    @test_throws "No one called agent:Claudea" K.update_task!(kb, "NE-1"; assignee = "agent:Claudea", by = me)
    @test_throws "No one called Bea" K.assignee_id(kb, "Bea")
    @test [p.id for p in K.people(kb) if p.agent] == K.AGENTS

    # The API behind the Projects page: a person's changes, and the board read back.
    api(method, path, body = nothing) = (r = K.handle(kb, K.HTTP.Request(method, path, ["Content-Type" => "application/json"],
                                                                         body === nothing ? "" : K.JSON.json(body)));
                                         (r.status, K.JSON.parse(String(r.body))))
    @test api("POST", "/api/projects", Dict("name" => "Web", "key" => "web"))[2]["key"] == "WEB"
    s, t = api("POST", "/api/tasks", Dict("project" => "WEB", "title" => "Draw the board"))
    @test s == 200 && t["ref"] == "WEB-1" && t["status"] == "backlog" && !t["by_agent"]
    @test api("POST", "/api/tasks/WEB-1", Dict("status" => "in_progress", "blocked" => "Waiting on fonts"))[2]["blocked"] == "Waiting on fonts"
    @test api("POST", "/api/tasks/WEB-1/notes", Dict("text" => "Looks good"))[2]["activity"][end]["kind"] == "comment"
    @test api("POST", "/api/tasks/WEB-1/notes", Dict("text" => "Why fonts?", "kind" => "question"))[2]["activity"][end]["kind"] == "question"
    @test api("POST", "/api/tasks/WEB-1/notes", Dict("text" => "Done it", "kind" => "progress"))[1] == 400   # an agent's report
    # What waits on the person comes as lists, also those that are empty.
    s, w = api("GET", "/api/tasks/waiting")
    @test s == 200 && all(v -> v isa AbstractVector, values(w)) && any(isempty, values(w)) && haskey(w, "findings")
    # Declining a proposal through the API: listed among the declined with why, and brought back.
    prop = api("POST", "/api/tasks", Dict("project" => "WEB", "title" => "Maybe later", "status" => "proposed"))[2]["ref"]
    @test api("POST", "/api/tasks/$prop/decline", Dict("reason" => "Not this term"))[1] == 200
    s, d = api("GET", "/api/projects/WEB/declined")
    @test s == 200 && [(x["ref"], x["reason"]) for x in d] == [(prop, "Not this term")]
    @test api("POST", "/api/tasks/$prop/decline", Dict("undo" => true))[2]["status"] == "proposed"
    api("POST", "/api/tasks/$prop/delete", Dict())
    # Sending a reviewed task back through the API.
    rv = api("POST", "/api/tasks", Dict("project" => "WEB", "title" => "Reviewed", "status" => "review"))[2]["ref"]
    s, t = api("POST", "/api/tasks/$rv/send-back", Dict("request" => "Add the legend.", "subtasks" => ["Legend"]))
    @test s == 200 && t["status"] == "in_progress" && t["sent_back"] && t["subtasks_list"][1]["title"] == "Legend"
    @test api("POST", "/api/tasks/$rv/send-back", Dict("request" => "Again"))[1] == 400            # not in review now
    api("POST", "/api/tasks/$rv/delete", Dict())
    s, b = api("POST", "/api/projects/WEB", Dict("description" => "The board's web page."))
    @test s == 200 && b["project"]["description"] == "The board's web page."
    @test api("GET", "/api/projects/WEB")[2]["milestones"] == []   # an empty list, before there are any
    @test api("GET", "/api/projects/FNREF1")[1] == 404                       # a key no project has
    # Findings through the API: made, listed, given evidence (named), changed, and their versions.
    s, f = api("POST", "/api/findings", Dict("project" => "WEB", "claim" => "The board loads fast"))
    @test s == 200 && f["ref"] == "WEB-F1" && f["status"] == "draft"
    @test [(x["ref"], x["page"]) for x in api("GET", "/api/findings?project=WEB")[2]] == [("WEB-F1", K.ref_link(kb.config, "WEB-F1"))]
    s, f = api("POST", "/api/findings/WEB-F1/evidence", Dict("kind" => "task", "target" => "WEB-1"))
    @test s == 200 && only(f["sources"])["label"] == "Draw the board" && only(f["sources"])["evidence"] == only(f["evidence"])["id"]
    @test api("POST", "/api/findings/WEB-F1", Dict("status" => "contested"))[1] == 400          # without a reason
    s, f = api("POST", "/api/findings/WEB-F1", Dict("status" => "contested", "reason" => "Measured on one machine"))
    @test s == 200 && f["status_reason"] == "Measured on one machine"
    api("POST", "/api/findings/WEB-F1", Dict("status" => "draft"))
    s, f = api("POST", "/api/findings/WEB-F1", Dict("status" => "accepted"))
    @test s == 200 && f["status"] == "accepted" && f["versions"] == 3 && length(api("GET", "/api/findings/WEB-F1/versions")[2]) == 3
    @test api("POST", "/api/findings/WEB-F1/evidence/$(only(f["evidence"])["id"])/delete", Dict())[2]["evidence"] == []
    @test api("GET", "/api/findings/WEB-F9")[1] == 404 && api("GET", "/api/findings")[1] != 200
    # Started from a task, which is its first source; the board counts the project's findings.
    s, f = api("POST", "/api/findings", Dict("project" => "WEB", "claim" => "Cards redraw only when changed", "task" => "WEB-1"))
    @test s == 200 && [(x["kind"], x["target"]) for x in f["sources"]] == [("task", "WEB-1")]
    @test api("GET", "/api/projects/WEB")[2]["findings"] == 2
    @test [x["ref"] for x in api("GET", "/api/findings?project=WEB&q=redraw")[2]] == ["WEB-F2"]
    # The project's map, as a notebook reads it, with the task the new finding rests on.
    m = K.read_project_map(api("GET", "/api/projects/WEB/map")[2])
    @test isempty(m.code)                                                             # no codebase
    @test m.key == "WEB" && haskey(m.tasks, "WEB-1") && any(f -> f.ref == "WEB-F2" && f.tasks == ["WEB-1"], m.findings)
    @test api("POST", "/api/findings/WEB-F1/archive", Dict())[2]["archived_at"] != "" && api("GET", "/api/projects/WEB")[2]["findings"] == 1
    @test [x["ref"] for x in api("GET", "/api/findings?project=WEB&archived=1")[2]] == ["WEB-F1"]
    @test api("POST", "/api/findings/WEB-F1/archive", Dict("restore" => true))[2]["archived_at"] == ""
    @test api("POST", "/api/findings/WEB-F1/delete", Dict())[1] == 400                     # accepted: archived, not deleted
    @test api("POST", "/api/findings/WEB-F2/delete", Dict())[2]["deleted"] == "WEB-F2" && api("GET", "/api/findings/WEB-F2")[1] == 404
    s, found = api("GET", "/api/tasks/search?q=draw&project=WEB")
    @test s == 200 && found[1]["ref"] == "WEB-1" && found[1]["matches"][1]["field"] == "title"
    s, found = api("GET", "/api/tasks/references?q=draw")
    @test s == 200 && Dict("kind" => "task", "target" => "WEB-1", "label" => "WEB-1", "detail" => "Draw the board") in found
    @test api("POST", "/api/tasks/WEB-1/links", Dict("kind" => "paper", "target" => "2402.00785"))[2]["links"][1]["target"] == "2402.00785"
    @test api("POST", "/api/projects/WEB/milestones", Dict("name" => "v1", "due" => "2026-12-01"))[1] == 200
    s, b = api("GET", "/api/projects/web")
    @test s == 200 && [x["ref"] for x in b["tasks"]] == ["WEB-1"] && b["milestones"][1]["name"] == "v1" && length(b["statuses"]) == 6
    @test api("POST", "/api/tasks/WEB-1", Dict("status" => "nowhere"))[1] == 400
    @test api("GET", "/api/tasks/WEB-1")[2]["status"] == "in_progress"
    @test api("POST", "/api/tasks/WEB-1/delete", Dict())[2]["deleted"] == 1 && api("GET", "/api/tasks/WEB-1")[1] == 404
    # Starting, the service answers the board's first requests once, so the first person need not wait.
    @test K.warm_up(kb) >= 10

    # The agents' tools: plans proposed, refusals as answers, and changes recorded for whom the agent works.
    K._KB[] = kb
    try
        tools = Dict(t.name => t.f for t in K.TOOLS[])
        # Whom an agent works for comes from its MCP session (see `mcp_person`), not from the call.
        @test !any(f -> any(m -> :by in Base.kwarg_decl(m), methods(f)), values(tools))
        K.MCP_CALLERS["s-ada"] = (K.Caller(nothing, "Ada", "", Set(K.PERMISSION_NAMES), :token, nothing), K.Dates.now())
        as_ada(f) = task_local_storage(f, :gate_caller, "s-ada")
        # An agent working for someone outside a project does not reach it.
        K.MCP_CALLERS["s-bea"] = (K.Caller(nothing, "Bea", "", Set(["tasks.view", "tasks.edit"]), :token, nothing), K.Dates.now())
        as_bea(f) = task_local_storage(f, :gate_caller, "s-bea")
        @test startswith(as_bea(() -> tools["plan"]("DM", "Not mine")), "⛔ No project DM")
        @test startswith(as_bea(() -> tools["task"]("DM-1")), "⛔ No project DM") && !occursin("DM:", as_bea(() -> tools["projects"]()))
        # A shared service serving /mcp refuses a call from no one it knows, rather than act as whoever
        # runs it, and an agent it opened for someone acts with that person's access and no more. One
        # giving its tools to this machine's sessions instead (`--kaimon`) acts for whoever runs it.
        K.SHARED_MODE[] = true
        try
            @test occursin("DM-1 [", tools["task"]("DM-1"))
            K.EMBEDDED[] = K.EmbeddedKaimon(; port = 1, key = "k", config_dir = mktempdir(), cache_dir = mktempdir())
            @test startswith(tools["task"]("DM-1"), "⛔ Not permitted: this tool call is from no one the service knows")
            @test startswith(tools["task_attach"]("DM-1"; path = "~/.ssh/id_ed25519"), "⛔ Not permitted")
            K.act_for!("zemi-chat-c1", K.session_owner("s-bea"))
            task_local_storage(:gate_agent_id, "zemi-chat-c1") do
                @test startswith(tools["task"]("DM-1"), "⛔ No project DM")
            end
            K.stop_acting!("zemi-chat-c1")
            task_local_storage(:gate_agent_id, "zemi-chat-c1") do
                @test startswith(tools["task"]("DM-1"), "⛔ Not permitted")
            end
        finally
            K.SHARED_MODE[] = false
            K.EMBEDDED[] = nothing
        end
        out = as_ada(() -> tools["plan"]("DM", "Survey the field"; body = "Find the key papers.", subtasks = "- Search\n- Read the top five\n\n"))
        @test occursin("DM-6 proposed, with 2 subtask(s)", out) && occursin("## Subtasks", out) && occursin("Claude for Ada (agent)", out)
        @test startswith(tools["task_update"]("DM-6"; status = "ready"), "⛔ DM-6 waits for a person's approval")
        @test occursin("DM-1 [In progress", tools["tasks"](; project = "DM")) && !occursin("DM-7", tools["tasks"](; project = "DM"))
        @test occursin("DM-7", tools["tasks"](; project = "DM", all = true))
        noted = as_ada(() -> tools["task_note"]("dm-6", "Looked at the arXiv lists"))
        @test occursin("Noted on DM-6 (note ", noted)
        n = parse(Int, match(r"note (\d+)", noted)[1])
        @test as_ada(() -> tools["task_note_edit"]("DM-6", n, "Looked at the arXiv listings")) == "Edited note $n on DM-6."
        stamp = only(K.note_history(kb, n)).at
        @test occursin("[note $n, edited $stamp]: reported: Looked at the arXiv listings", tools["task"]("DM-6"))
        @test occursin("DM: Demo · ", tools["projects"](; path = root)) && occursin("No project for", tools["projects"](; path = tempdir()))
        @test occursin("First · due 2026-11-01 · 0/1 done", tools["milestones"]("DM"))
        @test startswith(tools["task"]("DM-404"), "⛔ No task DM-404")
        @test occursin("made active", tools["milestone_create"]("DM", "Second"; active = true))
        @test occursin("Second · 0/0 done · active", tools["milestones"]("DM")) && occursin("active milestone Second", tools["projects"]())
        @test occursin("First is DM's active milestone", tools["milestone_activate"]("DM", "First"))
        @test tools["milestone_update"]("DM", "Second"; due = "2026-11-20") == "Milestone Second of DM: due 2026-11-20."
        @test tools["milestone_update"]("DM", "Second"; due = "none") == "Milestone Second of DM: no end date."
        @test occursin("First is done", tools["milestone_done"]("DM", "First")) && occursin("open again", tools["milestone_done"]("DM", "First"; reopen = true))
        tools["milestone_activate"]("DM", "First")
        # A task sent back from review says so first, with what the person wrote.
        K.update_task!(kb, "DM-1"; status = "review", by = bot)
        K.note_task!(kb, "DM-1", "The second step misses the point."; by = me)
        K.update_task!(kb, "DM-1"; status = "ready", by = me)
        @test startswith(tools["task"]("DM-1"), "Sent back from review by Rowan, who wrote:\n> The second step misses the point.")
        K.update_task!(kb, "DM-1"; status = "in_progress", by = bot)
        @test startswith(tools["task"]("DM-1"), "Sent back")                  # while it is being reworked
        @test K.next_task(kb, "DM") == "DM-1"                                    # rework first
        K.update_task!(kb, "DM-1"; status = "review", by = bot)
        @test !startswith(tools["task"]("DM-1"), "Sent back")

        # What to work on next: approved, unblocked, highest priority first; taking it starts it.
        K.update_task!(kb, "DM-3"; status = "done", by = me)
        @test occursin("Nothing approved", tools["next_task"]("DM")) && occursin("task_wait", tools["next_task"]("DM"))
        # A project's description, set by its people, comes with work to do, not with nothing.
        K.update_project!(kb, "DM"; description = "Demo work: keep plans short.", by = me)
        @test startswith(tools["next_task"]("DM"), "Nothing approved")
        @test_throws "Only a person" K.update_project!(kb, "DM"; description = "Mine now", by = bot)
        # With nothing to do, an agent waits for people: it hears what a person does, not what agents do.
        waiter = @async tools["task_wait"]("DM"; minutes = 0.5)
        sleep(0.3)
        K.note_task!(kb, "DM-1", "Agent chatter"; by = bot)
        sleep(0.3)
        @test !istaskdone(waiter)
        @test [w.agent for w in K.agents_at_work(kb, "DM").waiting] == [K.tool_actor().name]   # shown on the board while it waits
        K.note_task!(kb, "DM-1", "Go ahead with it"; by = me)
        @test timedwait(() -> istaskdone(waiter), 10) == :ok
        heard = fetch(waiter)
        @test occursin("DM-1", heard) && occursin("Rowan wrote: Go ahead with it", heard) && !occursin("chatter", heard)
        @test startswith(tools["task_wait"]("DM"; minutes = 0.01), "Nothing from people on DM")
        K.create_task!(kb, "DM", "Low"; status = "ready", priority = 3, by = me)                    # DM-9
        @test startswith(tools["next_task"]("DM"), "## Project DM: context from its people\n\nDemo work: keep plans short.")
        K.update_project!(kb, "DM"; description = "", by = me)
        @test !startswith(tools["next_task"]("DM"), "## Project")
        # Work approved before the wait began ends it at once: approving it was not missed.
        @test startswith(tools["task_wait"]("DM"; minutes = 5.0), "In DM, waiting for you already: DM-9 is approved and unblocked")
        K.create_task!(kb, "DM", "Waiting"; status = "ready", priority = 1, by = me)                # DM-10
        K.create_task!(kb, "DM", "Urgent"; status = "ready", priority = 1, by = me)                 # DM-11
        K.link_task!(kb, "DM-5", "blocks", "DM-10"; by = me)                                         # DM-5 is open
        @test K.next_task(kb, "DM") == "DM-11"
        out = as_ada(() -> tools["next_task"]("DM"; take = true))
        @test K.task(kb, "DM-11").status == "in_progress" && K.task(kb, "DM-11").assignee == K.AGENT_ASSIGNEE
        # A task in a project with a codebase comes with how its commits name it; one in a project without, not.
        @test startswith(out, "Commits in DM's codebase that do this task end with a trailer line, `Tasks: DM-11`") &&
              occursin("\n\nTaken: DM-11", out) && only(K.commit_relations("Do it\n\nTasks: DM-11")) == ("DM-11" => "part")
        K.create_project!(kb, "Plain"; key = "PL", by = me)
        @test K.commit_naming("PL-1") == "" && K.commit_naming("dm-11") == K.commit_naming("DM-11") != ""
        K.update_task!(kb, "DM-5"; status = "done", by = me)                                         # DM-10 unblocked
        @test K.next_task(kb, "DM") == "DM-10"
        @test isempty(K.agents_at_work(kb, "DM").waiting)
        # What agents are at work on: tasks in progress they changed or read lately, and those above them.
        step = K.create_task!(kb, "DM", "A step"; parent = "DM-11", status = "in_progress", by = me)
        as_ada(() -> tools["task"](step))
        at = K.agents_at_work(kb, "DM").tasks
        @test [(a.ref, a.agent, a.via) for a in at] == [(step, "Claude for Ada", ""), ("DM-11", "Claude for Ada", step)]
        K.update_task!(kb, step; status = "done", by = me)
        @test [a.ref for a in K.agents_at_work(kb, "DM").tasks] == ["DM-11"]

        # Attachments: a file on this machine by its path (for an agent running here), or its bytes.
        file = tempname() * ".png"
        write(file, UInt8[0x89, 0x50, 0x4e, 0x47, 1, 2, 3])
        @test occursin("(note ", tools["task_attach"]("DM-11"; path = file, caption = "The scan"))
        @test startswith(last(K.task(kb, "DM-11").activity).text, "The scan\n\n![The scan](media/")
        @test startswith(as_ada(() -> tools["task_attach"]("DM-11"; path = file)), "⛔ A path is read on the knowledge base's machine")
        @test startswith(as_ada(() -> tools["task_attach"]("DM-11"; data = K.base64encode(UInt8[5, 6]), name = "data.csv")), "Attached data.csv")
        @test occursin("[data.csv](media/", last(K.task(kb, "DM-11").activity).text)
        @test startswith(as_ada(() -> tools["task_attach"]("DM-11"; data = "eA==")), "⛔ Name the file")
        # Local paths in Markdown: kept and linked by address for an agent here, refused for one elsewhere
        # (which cannot be read here) naming the upload tool; links to the site's pages are left alone.
        tools["task_note"]("DM-11", "Here: ![p]($file) and [site](/kb/index.html)")
        here = last(K.task(kb, "DM-11").activity).text
        @test occursin("![p](media/", here) && occursin("[site](/kb/index.html)", here)
        refused = as_ada(() -> tools["task_note"]("DM-11", "Mine: ![p]($file)"))
        @test startswith(refused, "⛔") && occursin("media_upload", refused) && !occursin("Mine:", last(K.task(kb, "DM-11").activity).text)
        @test startswith(tools["task_note"]("DM-11", "Gone: ![p](/tmp/no-such-figure.png)"), "⛔ No file /tmp/no-such-figure.png")
        # A file uploaded from elsewhere is attached by its reference.
        a = K.add_media!(kb, UInt8[0x89, 0x50, 0x4e, 0x47, 9], "wave.png"; by = "Claude for Ada", project = "DM")
        @test startswith(as_ada(() -> tools["task_attach"]("DM-11"; media = a.address, caption = "The wave")), "Attached wave.png")
        # One the caller may not have (of no project they see, attached by someone else) is not there for them.
        hidden = K.add_media!(kb, UInt8[0x89, 0x50, 0x4e, 0x47, 10], "hidden.png"; by = "someone")
        @test startswith(as_ada(() -> tools["task_attach"]("DM-11"; media = hidden.address)), "⛔ No file")
        @test isempty(K.query(kb, "SELECT 1 FROM media_projects WHERE hash = ?", (hidden.hash,)))
        @test occursin("![The wave]($(a.address))", last(K.task(kb, "DM-11").activity).text)
        @test startswith(as_ada(() -> tools["task_attach"]("DM-11"; media = "media/$("0"^64)/x.png")), "⛔ No file")
        # The link is the service's, or where this process serves the knowledge base.
    K.SERVED_AT[] = "http://localhost:8123"
    link = try as_ada(() -> tools["media_upload"]("DM-11"; name = "fig.png")) finally K.SERVED_AT[] = "" end
    @test occursin("curl -sS -T fig.png \"http", link)
        # Reading a task shows the agent its images, after the text.
        seen = tools["task"]("DM-11")
        @test startswith(seen, K.kaimon().KaimonGate.MCP_CONTENT_SENTINEL) && occursin("\"mimeType\":\"image/png\"", seen)
        @test !startswith(tools["task"]("DM-1"), K.kaimon().KaimonGate.MCP_CONTENT_SENTINEL)          # none to show
        # The files it has besides are listed with how to see them, and `media` opens each: a PDF's text and
        # a page drawn, a text file's text, an SVG drawn; not one the caller may not have.
        sentinel = K.kaimon().KaimonGate.MCP_CONTENT_SENTINEL
        text_of(r) = startswith(r, sentinel) ? K.JSON.parse(r[ncodeunits(sentinel)+1:end])["content"][1]["text"] : r
        dir = mktempdir()
        page_file(n, text) = (f = joinpath(dir, "p$n.txt");
                              write(f, "%%MediaBox 0 0 612 792\n%%Font F1 Helvetica\nBT /F1 10 Tf 72 700 Td ($text) Tj ET\n"); f)
        run(`$MUTOOL create -o $(joinpath(dir, "scan.pdf")) $(page_file(1, "Tide gauge readings.")) $(page_file(2, "Second page."))`)
        pdf = K.add_media!(kb, read(joinpath(dir, "scan.pdf")), "scan.pdf"; by = "Ada", project = "DM")
        csv = K.add_media!(kb, Vector{UInt8}("depth,temp\n1,12.5\n"), "readings.csv"; by = "Ada", project = "DM")
        svg = K.add_media!(kb, Vector{UInt8}("<svg xmlns='http://www.w3.org/2000/svg' width='40' height='20'><rect width='40' height='20' fill='red'/></svg>"),
                           "box.svg"; by = "Ada", project = "DM")
        # Reusing these bytes keeps the first upload time on the file and in both tool outputs.
        first_upload = "2026-01-07T23:55:04Z"
        K.execute!(kb, "UPDATE media SET added_at = ? WHERE hash = ?", (first_upload, csv.hash))
        reused = K.add_media!(kb, Vector{UInt8}("depth,temp\n1,12.5\n"), "copy.csv"; by = "Rowan", project = "PL")
        @test reused.hash == csv.hash
        tools["task_note"]("DM-11", "The readings: [scan]($(pdf.address)) and [table]($(csv.address))")
        listed = text_of(tools["task"]("DM-11"))
        @test occursin("## Files attached, not shown here", listed) && occursin("`$(pdf.address)`: a PDF", listed) &&
              occursin("media(\"$(pdf.address)\")", listed) && occursin("`$(csv.address)`: text", listed)
        @test occursin("first uploaded $first_upload", only(filter(line -> startswith(line, "- `$(csv.address)`"), split(listed, '\n'))))
        @test occursin("first uploaded $first_upload by Ada", tools["media"](reused.address))
        opened = tools["media"](pdf.address)
        @test occursin("Tide gauge readings.", text_of(opened)) && occursin("2 pages", text_of(opened)) && occursin("\"mimeType\":\"image/png\"", opened)
        second = tools["media"](pdf.address; page = 2)
        @test occursin("Page 2 of 2", text_of(second)) && occursin("Second page.", text_of(second)) && !occursin("Tide gauge", text_of(second))
        @test startswith(tools["media"](pdf.address; page = 3), "⛔ scan.pdf has no page 3")
        @test occursin("depth,temp\n1,12.5", tools["media"](csv.address))
        @test occursin("\"mimeType\":\"image/png\"", tools["media"](svg.address))
        @test startswith(as_ada(() -> tools["media"](hidden.address)), "⛔ No file")
        @test startswith(tools["media"]("scan.pdf"), "⛔ A file is named media/")

        # Findings: an agent drafts one from its task, cites and adds sources; a person accepts it.
        @test as_ada(() -> tools["finding_draft"]("DM", "The key papers agree on the method"; task = "DM-11",
                                                    body = "Both @arXiv:2402.00785 and @DM-1 say so.")) == "Drafted DM-F1."
        @test startswith(as_bea(() -> tools["finding_draft"]("DM", "Not mine")), "⛔ No project DM")
        @test startswith(as_ada(() -> tools["finding_evidence"]("DM-F1", "result:0.42"; detail = "[1]")), "⛔ detail is a JSON object")
        added = as_ada(() -> tools["finding_evidence"]("DM-F1", "result:0.42"; detail = "{\"notebook\": \"scan.jl\"}"))
        @test startswith(added, "Added source ")
        out = tools["finding"]("dm-f1")
        @test startswith(out, "DM-F1 [draft] The key papers agree on the method") && occursin("By Claude for Ada (agent)", out)
        @test occursin("- [", out) && occursin("] task DM-11 (Urgent)", out) && occursin("result 0.42; notebook scan.jl", out)
        @test occursin("task DM-1 (", out) && occursin(", cited", out)
        noted = as_ada(() -> tools["finding_evidence"]("DM-F1", "@DM-11"; note = "Its scan **agrees**."))
        @test startswith(noted, "Added source ") && occursin("\n  Its scan **agrees**.\n", tools["finding"]("DM-F1"))
        @test startswith(as_ada(() -> tools["finding_evidence"]("DM-F1", "@DM-11 and @DM-1")), "⛔ Name one source")
        @test as_ada(() -> tools["finding_update"]("DM-F1"; claim = "The key papers agree")) == "Updated DM-F1."
        @test occursin("DM-F1 [draft] The key papers agree", tools["findings"]("DM"))
        # Served, the answers give the addresses of the pages they name, to hand people.
        K.SERVED_AT[] = "https://kb.example.org"
        try
            at = "https://kb.example.org"
            @test endswith(tools["findings"]("DM"), "The key papers agree\n  $at/findings#DM-F1")
            out = tools["finding"]("DM-F1")
            @test occursin("\nPage: $at/findings#DM-F1\n", out) && occursin("\n  $at/projects#DM-11\n", out)
            @test as_ada(() -> tools["finding_update"]("DM-F1"; claim = "The key papers agree")) == "Updated DM-F1.\n  $at/findings#DM-F1"
            @test occursin("Page: $at/projects#DM-11", tools["task"]("DM-11"))   # (with images, the answer is JSON)
            @test K.document_link(kb.config, "2402.00785") == "$at/kb/papers/2402-00785"
            @test K.document_link(kb.config, "rec-upload-a") == "$at/kb/records/rec-upload-a"
            @test K.site_link(kb.config, "/kb/code/code-kb/") == "$at/kb/code/code-kb/"
        finally
            K.SERVED_AT[] = ""
        end
        K.update_finding!(kb, "DM-F1"; status = "accepted", by = me)
        @test startswith(as_ada(() -> tools["finding_update"]("DM-F1"; body = "More")), "⛔ DM-F1 is accepted")
        n = parse(Int, match(r"Added source (\d+)", added)[1])
        @test startswith(as_ada(() -> tools["finding_evidence"]("DM-F1", ""; remove = n)), "⛔ DM-F1 is not a draft")
        K.update_finding!(kb, "DM-F1"; status = "contested", reason = "Only two papers.", by = me)
        @test occursin("\nContested by Rowan: Only two papers.\n", tools["finding"]("DM-F1"))
        # Comments: an agent's, then corrected, shown in the finding's activity with its changes.
        said = as_ada(() -> tools["finding_comment"]("DM-F1", "A third paper agrees: @arXiv:2402.00785"))
        n = parse(Int, match(r"comment (\d+)", said)[1])
        @test startswith(as_ada(() -> tools["finding_comment"]("DM-F1", "A third paper agrees."; note = n)), "Edited comment")
        out = tools["finding"]("DM-F1")
        @test occursin("## Activity", out) && occursin("Claude for Ada (agent): wrote [comment $n, edited]: A third paper agrees.", out) &&
              occursin("moved it from accepted to contested: Only two papers.", out)
        # An image in a comment is shown with the finding, and a PDF listed.
        tools["finding_comment"]("DM-F1", "The wave: ![wave]($(a.address)), and [the scan]($(pdf.address))")
        out = tools["finding"]("DM-F1")
        @test startswith(out, sentinel) && occursin("\"mimeType\":\"image/png\"", out) && occursin("`$(pdf.address)`: a PDF", text_of(out))
        # What the project found comes with its context for the next task.
        K.create_finding!(kb, "DM", "The survey covers the field"; by = bot)
        K.update_finding!(kb, "DM-F2"; status = "accepted", by = me)
        @test startswith(tools["next_task"]("DM"), "## What DM has found (read one with `finding`)\n\n- DM-F2 The survey covers the field\n" *
                                                    "- DM-F1 [contested: Only two papers.] The key papers agree\n\n---\n\n")
        @test tools["findings"]("DM"; status = "superseded") == "No findings in DM superseded."
        # Its library is counted by kind; only what people said matters is listed.
        for (key, title) in (("R1", "A data portal"), ("R2", "A news story"), ("R3", "A statistics yearbook"))
            K.put_resource!(kb, "zotero", K.Resource(; key, title, type = "dataset", projects = ["DM"]); read = false)
        end
        portal = K.resource_id("zotero", "R1")
        K.library_add!(kb, "DM", portal; why = "Where the rain records come from", by = me)
        ctx = tools["next_task"]("DM")
        @test occursin("## What DM works from\n\nIts library holds 3 resources", ctx) && occursin("`library(\"DM\")` lists them", ctx)
        @test occursin("- $portal A data portal: Where the rain records come from\n", ctx) && !occursin("A news story", ctx)
        @test occursin("- resource $portal (A data portal): Where the rain records come from", K.format_library(kb, "DM"))
    finally
        K._KB[] = nothing
        close(kb)
    end
end

@zset "notebooks rendered before the pages moved" begin
    # A rendering links the papers' pages where they were when it was made; a build brings it up to /kb.
    dir = mktempdir()
    old = joinpath(dir, "tides", "slate-bundle.json")
    mkpath(dirname(old))
    write(old, "[Ada 2020](slate-docpage:generated/kb/papers/2005-07226.md); [x](slate-docpage:kb/papers/2401-00001.md)")
    write(joinpath(dir, "now.json"), "slate-docpage:generated/kb/papers/a.md")            # not a bundle: left alone
    @test K.upgrade_renders!(dir) == 1 && K.upgrade_renders!(dir) == 0
    @test read(old, String) == "[Ada 2020](slate-docpage:kb/papers/2005-07226.md); [x](slate-docpage:kb/papers/2401-00001.md)"
    @test occursin("generated/kb", read(joinpath(dir, "now.json"), String))
end

@zset "the site's parts, published with the dataset" begin
    # The content's notebooks, as two machines have them: the publisher's, with a notebook rendered, and a consumer's.
    function content!(c)
        nbs = mkpath(K.content_path(c, "notebooks"))
        write(joinpath(nbs, "nb.jl"), "#%% md id=a\nHello\n")
        mkpath(joinpath(nbs, "papers", "p1"))
        write(joinpath(nbs, "papers", "p1", "deep.jl"), "#%% md id=b\nDeep\n")   # a paper's
        write(joinpath(nbs, "Manifest.toml"), "resolved here: $(rand())\n")       # each machine's own
        return c
    end
    # What builds write and hidden folders are not sources; the pages' theme is, and the content.
    package = mktempdir()
    mkpath(joinpath(package, "src")); write(joinpath(package, "src", "a.jl"), "x = 1\n")
    c = content!(temp_config())
    d0 = K.site_source_digest(c; package)
    for (dir, f) in (("generated", "x.md"), (joinpath(".vitepress", "cache"), "c.js"), (".hidden", "h.md"))
        mkpath(joinpath(package, "docs", "src", dir)); write(joinpath(package, "docs", "src", dir, f), "written")
    end
    @test K.site_source_digest(c; package) == d0 && all(K.site_source_digest(c; package) == d0 for _ in 1:20)
    mkpath(joinpath(package, "docs", "src", ".vitepress", "theme"))
    write(joinpath(package, "docs", "src", ".vitepress", "theme", "overrides.css"), "a {}")
    d1 = K.site_source_digest(c; package)
    @test d1 != d0
    mkpath(K.content_path(c, "pages")); write(K.content_path(c, "pages", "about.md"), "# About")
    @test K.site_source_digest(c; package) != d1
    # Beside a build folder: the site's packages less the browser tests'; installed ones are kept until they change.
    beside = mktempdir()
    mkpath(joinpath(beside, "node_modules", "x"))
    @test K.site_packages!(beside) && !isdir(joinpath(beside, "node_modules"))
    written = K.JSON.parsefile(joinpath(beside, "package.json"))
    @test haskey(written["dependencies"], "vitepress") && !haskey(get(written, "devDependencies", Dict()), "playwright-core")
    mkpath(joinpath(beside, "node_modules", "x"))
    @test !K.site_packages!(beside) && isdir(joinpath(beside, "node_modules", "x"))
    @test !K.site_packages!(joinpath(pkgdir(K), "docs"))
    @test sort(first.(K.site_notebooks(c))) == ["deep", "nb"]
    pub = open_kb(content!(temp_config(; layers = Layer[], dataset = DatasetConfig(; stream = "pub"))))
    con = open_kb(content!(temp_config(; layers = Layer[])))
    @test K.site_source_digest(pub.config) == K.site_source_digest(con.config)
    sha = K.notebook_sha(K.content_path(pub.config, "notebooks", "nb.jl"))
    bundle = joinpath(K.slate_dir(pub.config), "nb")
    mkpath(joinpath(bundle, "cells"))
    write(joinpath(bundle, "slate-bundle.json"), K.JSON.json(Dict("schema" => 1, "inputs" => Dict("(notebook)" => sha), "cells" => [])))
    write(joinpath(bundle, "cells", "a.html"), "<p>Hello</p>")
    deep = joinpath(K.slate_dir(pub.config), "deep")
    mkpath(deep)
    write(joinpath(deep, "slate-bundle.json"),
          K.JSON.json(Dict("schema" => 1, "inputs" => Dict("(notebook)" => K.notebook_sha(K.content_path(pub.config, "notebooks", "papers", "p1", "deep.jl"))), "cells" => [])))
    add_papers!(pub, ["2609.00001"])
    # The publisher's site, built with its sources recorded.
    store = K.DirStore(mktempdir())
    K.publish!(pub; store, site_parts = true)                   # before any build: the site goes up as null
    @test K.JSON.parsefile(joinpath(store.dir, "streams", "pub.json"))["site"] === nothing
    # A site like VitePress's: a page loading a script named by its content's hash, and two chunks of one name.
    page(app) = "<script src=\"/assets/app.$app.js\"></script><link href=\"/assets/chunks/index.Aaaaaaa1.js\">home"
    function build!(app)
        sleep(1)                                                    # a build is named by the second it starts
        K.build_site!(pub.config; build = (out, log) -> begin
            site = joinpath(out, "1")
            mkpath(joinpath(site, "assets", "chunks"))
            write(joinpath(site, "index.html"), page(app))
            write(joinpath(site, "assets", "app.$app.js"), "app $app")
            write(joinpath(site, "assets", "chunks", "index.Aaaaaaa1.js"), "one")
            write(joinpath(site, "assets", "chunks", "index.Bbbbbbb2.js"), "two")
            write(joinpath(site, K.DOCUMENTS_FILE), K.documents_digest(pub))         # as site.jl writes it
        end)
        return K.JSON.parsefile(dirname(K.current_site(pub.config)) * ".json")
    end
    info = build!("Xxxxxxx1")
    @test !K.site_outdated(pub.config)
    K.publish!(pub; store, site_parts = true)
    m = K.JSON.parsefile(joinpath(store.dir, "streams", "pub.json"))
    @test m["notebooks"]["nb"]["notebook"] == sha && haskey(m["notebooks"], "deep") && m["site"]["build"] == info["build"]
    @test m["site"]["refs"] == Dict("assets/app.js" => "assets/app.Xxxxxxx1.js")          # the index chunks share a name
    packed = Set("site/packs/$(e["hash"]).tar.zst" for e in values(m["site"]["packs"]))
    @test Set(K.list_objects(store, "site/")) == packed
    # The consumer takes the render and serves the site, which nothing here differs from.
    K.pull!(con; store, site_parts = true)
    @test read(joinpath(K.slate_dir(con.config), "nb", "cells", "a.html"), String) == "<p>Hello</p>" && K.published_renders_current(con.config)
    @test read(joinpath(K.current_site(con.config), "index.html"), String) == page("Xxxxxxx1")
    @test K.published_site_current(con.config; db = () -> con)
    # A build whose script changed: its pack alone goes up and comes down; the page's is the same.
    build!("Yyyyyyy2")
    K.publish!(pub; store, site_parts = true)
    m2 = K.JSON.parsefile(joinpath(store.dir, "streams", "pub.json"))
    changed = [n for (n, e) in m2["site"]["packs"] if e["hash"] != get(get(m["site"]["packs"], n, Dict()), "hash", "")]
    @test changed == ["runtime"]
    @test K.stable_path("assets/index.md.Cp4ouCgi.lean.js") == "assets/index.md.lean.js"
    # Files that change together share a pack: a document's page, scripts and figures; the pages
    # listing every document with the data files; VitePress's scripts that change with any change.
    s = mktempdir()
    files = Dict("kb/papers/2609-00001.html" => "", "assets/kb_papers_2609-00001.md.Aaaaaaa1.js" => "",
                 "assets/kb_papers_2609-00001.md.Aaaaaaa1.lean.js" => "", "assets/2609-00001-1.Bbbbbbb1.png" => "",
                 "kb/timeline.html" => "", "papers.json" => "", "assets/chunks/theme.Ccccccc1.js" => "",
                 "assets/chunks/index.Ddddddd1.js" => "import{a}from\"./theme.Ccccccc1.js\";",
                 "assets/chunks/index.Eeeeeee1.js" => "export const b = 1", "notes/x.html" => "")
    for (f, text) in files
        mkpath(dirname(joinpath(s, f))); write(joinpath(s, f), text)
    end
    names = K.pack_names(s, collect(keys(files)))
    @test length(unique(names[f] for f in keys(files) if occursin("2609-00001", f))) == 1 && startswith(names["assets/2609-00001-1.Bbbbbbb1.png"], "docs-")
    @test names["kb/timeline.html"] == names["papers.json"] == "hub"
    @test names["assets/chunks/theme.Ccccccc1.js"] == names["assets/chunks/index.Ddddddd1.js"] == "runtime"
    @test startswith(names["assets/chunks/index.Eeeeeee1.js"], "chunks-") && startswith(names["notes/x.html"], "pages-")
    K.pull!(con; store, site_parts = true)
    @test read(joinpath(K.current_site(con.config), "index.html"), String) == page("Yyyyyyy2")
    @test length(readdir(K.site_packs_dir(con.config))) == length(m2["site"]["packs"])     # the replaced pack is gone
    # Publishing again keeps the packs of this manifest and the one before; older ones are deleted, once
    # past the grace a new one no manifest names yet has (another member's, for a manifest still to come).
    saved_grace = K.PRUNE_GRACE[]
    K.PRUNE_GRACE[] = K.Dates.Second(-1)
    build!("Zzzzzzz3")
    K.publish!(pub; store, site_parts = true)
    K.PRUNE_GRACE[] = saved_grace
    m3 = K.JSON.parsefile(joinpath(store.dir, "streams", "pub.json"))
    kept = Set("site/packs/$(e["hash"]).tar.zst" for mm in (m2, m3) for e in values(mm["site"]["packs"]))
    @test Set(K.list_objects(store, "site/")) == kept && length(kept) == length(m3["site"]["packs"]) + 1
    write(joinpath(store.dir, "site", "packs", "unnamed.tar.zst"), "another member's")
    K.publish!(pub; store, site_parts = true)
    @test isfile(joinpath(store.dir, "site", "packs", "unnamed.tar.zst"))
    # A site written before the latest documents is not published with them.
    saved = K.SITE_WAIT[]
    K.SITE_WAIT[] = (start = 0.0, build = 0.0)
    add_papers!(pub, ["2609.00002"])
    K.publish!(pub; store, site_parts = true)
    @test K.JSON.parsefile(joinpath(store.dir, "streams", "pub.json"))["site"] === nothing
    K.SITE_WAIT[] = saved
    # Once something differs, the site is built here: the content, or a document of one's own.
    page_file = K.content_path(con.config, "pages", "extra.md")
    mkpath(dirname(page_file)); write(page_file, "# Extra")
    @test !K.published_site_current(con.config; db = () -> con)
    rm(page_file)
    K.execute!(con, "INSERT INTO papers (doc_id, added_at) VALUES ('doc-0123456789', ?)", (K.now_iso(),))
    @test !K.published_site_current(con.config; db = () -> con)
    # A notebook changed here does not get the publisher's render; a site built from other sources is not taken.
    write(K.content_path(con.config, "notebooks", "nb.jl"), "#%% md id=a\nChanged\n")
    @test !K.published_renders_current(con.config)
    # A publisher with a document of its own not shared keeps its site to itself.
    K.execute!(pub, "INSERT INTO papers (doc_id, added_at) VALUES ('doc-0123456789', ?)", (K.now_iso(),))
    K.publish!(pub; store, site_parts = true)
    @test K.JSON.parsefile(joinpath(store.dir, "streams", "pub.json"))["site"] === nothing
    close(pub); close(con)
end

@zset "notebooks in codebases" begin
    nb = "try; import KaimonSlate; catch; end\n\n#%% md id=intro\n@md\"\"\"\n# Title\n\nWith \$x\$.\n\"\"\"\n\n#%% code id=setup\nusing Foo\nx = 1\n\n#%% code\n" *
         "\n# ╔═╡ Slate.env · notebook packages\n#   Foo 1.0.0 uuid\n# ╚═╡\n# ╔═╡ Slate.config · settings\n#   format = 2\n# ╚═╡\n"
    cells = K.slate_cells(nb)
    @test [(c.kind, c.id) for c in cells] == [("md", "intro"), ("code", "setup"), ("code", "")]
    @test cells[1].source == "# Title\n\nWith \$x\$." && cells[2].source == "using Foo\nx = 1" && cells[3].source == ""
    @test K.slate_cells("function f()\n    1\nend\n") === nothing
end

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

@zset "approving gives the work to whoever planned it" begin
    kb = open_kb(temp_config(layers = Layer[]))
    try
        me, bot = K.person("Rowan"), K.agent("Claude for Rowan")
        K.create_project!(kb, "Approvals"; key = "AP", by = me)
        plan = K.create_task!(kb, "AP", "Survey"; subtasks = ["Search", "Read"], by = bot)
        K.update_task!(kb, plan; status = "ready", by = me)
        @test all(t -> t.assignee == K.AGENT_ASSIGNEE, [K.task(kb, plan); K.task(kb, plan).subtasks_list])
        mine = K.create_task!(kb, "AP", "Think it over"; status = "proposed", by = me)
        K.update_task!(kb, mine; status = "ready", by = me)
        @test K.task(kb, mine).assignee == "rowan@example.org"       # by the account of whoever runs it
        given = K.create_task!(kb, "AP", "Already given"; by = bot)
        K.update_task!(kb, given; assignee = "Rowan", by = me)
        K.update_task!(kb, given; status = "ready", by = me)
        @test K.task(kb, given).assignee == "rowan@example.org"      # an assignee already set stays
    finally
        close(kb)
    end
end

@zset "findings" begin
    kb = open_kb(temp_config(layers = Layer[]))
    me, bot = K.person("Rowan"), K.agent("Claude for Rowan")
    K.create_project!(kb, "Edge"; key = "ED", by = me)
    t = K.create_task!(kb, "ED", "Scan the reef crest"; by = me)
    add_papers!(kb, ["2609.00001"])
    # A claim with its evidence: a paper's passage, a computed result with where it came from, the task.
    f = K.create_finding!(kb, "ed", "RRE gives the rotation number in fewer transits";
                          body = "On the saved settling, \$\\omega\$ to 1e-7 within 70 transits.",
                          evidence = [(; kind = "paper", target = "2609.00001", excerpt = "converges faster", page = 4),
                                      Dict("kind" => "result", "target" => "media/$("a"^64)/omega.png",
                                           "detail" => Dict("notebook" => "rotation_rre.jl", "commit" => "abc123")),
                                      (; kind = "task", target = t)], by = bot)
    @test f == "ED-F1" && K.finding_parts("ed-f1") == ("ED", 1)
    x = K.finding(kb, f)
    @test x.status == "draft" && x.by_agent && [e.kind for e in x.evidence] == ["paper", "result", "task"]
    @test x.evidence[1].excerpt == "converges faster" && x.evidence[1].page == 4 && x.evidence[2].detail["commit"] == "abc123"
    @test x.evidence[3].target == t && x.versions == 0
    # Building on it, or contradicting it; nothing that does not exist.
    g = K.create_finding!(kb, "ED", "Classification needs a 1e-12 threshold"; by = me)
    @test g == "ED-F2"
    K.add_evidence!(kb, g; kind = "finding", target = "ed-f1", by = me)
    K.add_evidence!(kb, g; kind = "finding", target = f, relation = "contradicts", by = me)
    @test [(e.target, e.relation) for e in K.finding(kb, g).evidence] == [("ED-F1", "builds_on"), ("ED-F1", "contradicts")]
    @test_throws "not its own evidence" K.add_evidence!(kb, g; kind = "finding", target = g, by = me)
    @test_throws "No paper" K.add_evidence!(kb, g; kind = "paper", target = "2609.99999", by = me)
    @test_throws "No task" K.add_evidence!(kb, g; kind = "task", target = "ED-99", by = me)
    @test_throws "Only a finding is built on" K.add_evidence!(kb, g; kind = "paper", target = "2609.00001", relation = "builds_on", by = me)
    @test_throws "No finding ED-F9" K.finding(kb, "ED-F9")
    # Agents draft; people accept, contest, supersede. Every change keeps what it replaced.
    K.update_finding!(kb, f; claim = "RRE gives the rotation number in 10 to 30 times fewer transits", by = bot)
    @test_throws "Only a person accepts" K.update_finding!(kb, f; status = "accepted", by = bot)
    K.update_finding!(kb, f; status = "accepted", by = me)
    @test_throws "an agent changes only drafts" K.update_finding!(kb, f; body = "More", by = bot)
    @test_throws "an agent changes only drafts" K.remove_evidence!(kb, f, K.finding(kb, f).evidence[1].id; by = bot)
    @test_throws "an agent changes only drafts" K.add_evidence!(kb, f; kind = "paper", target = "2609.00001", relation = "contradicts", by = bot)
    @test [(v.claim, v.status, v.changed_by) for v in K.finding_versions(kb, f)] ==
          [("RRE gives the rotation number in fewer transits", "draft", "Claude for Rowan"),
           ("RRE gives the rotation number in 10 to 30 times fewer transits", "draft", "Rowan")]
    @test K.finding(kb, f).status == "accepted" && K.finding(kb, f).versions == 2
    @test_throws "A finding is" K.update_finding!(kb, f; status = "settled", by = me)
    # Comments, among its changes; a comment is corrected only by its writer, keeping what it said.
    c = K.comment_finding!(kb, f, "Does this hold at the reef crest?"; by = me)
    K.comment_finding!(kb, f, "Yes: see @ED-F2."; by = bot)
    @test_throws "Only Rowan corrects" K.edit_finding_comment!(kb, f, c, "Changed"; by = bot)
    K.edit_finding_comment!(kb, f, c, "Does this hold near the reef crest?"; by = me)
    gone = K.comment_finding!(kb, f, "Posted twice."; by = me)
    @test_throws "Only Rowan removes" K.remove_finding_comment!(kb, f, gone; by = bot)
    K.remove_finding_comment!(kb, f, gone; by = me)
    @test !any(a -> a.kind == "comment" && a.id == gone, K.finding_activity(kb, f))
    @test_throws "A comment needs text" K.comment_finding!(kb, f, "  "; by = me)
    act = K.finding_activity(kb, f)
    @test [a.kind for a in act] == ["created", "source", "source", "source", "revised", "status", "comment", "comment"]
    @test act[5].text == "revised the claim" && act[5].who == "Claude for Rowan" && act[6].text == "moved it from draft to accepted"
    @test (act[7].text, act[7].edited, act[8].by_agent) == ("Does this hold near the reef crest?", true, true)
    @test K.JSON.parse(K.scalar(kb, "SELECT earlier FROM finding_comments WHERE id = ?", (c,)))[1]["text"] == "Does this hold at the reef crest?"
    @test [x.ref for x in K.findings(kb; project = "ED", status = "accepted")] == [f] && length(K.findings(kb; project = "ED")) == 2
    # Contesting or superseding it takes a reason, kept while it has that status and in its versions.
    @test_throws "Say why it is contested" K.update_finding!(kb, f; status = "contested", by = me)
    @test_throws "Say what supersedes it" K.update_finding!(kb, f; status = "superseded", reason = " ", by = me)
    K.update_finding!(kb, f; status = "contested", reason = "The scan used too few lines.", by = me)
    x = K.finding(kb, f)
    @test (x.status, x.status_reason, x.status_by) == ("contested", "The scan used too few lines.", "Rowan")
    K.update_finding!(kb, f; body = "With more lines.", by = me)
    @test K.finding(kb, f).status_reason == "The scan used too few lines."
    K.update_finding!(kb, f; status = "accepted", by = me)
    @test K.finding(kb, f).status_reason == "" && K.finding_versions(kb, f)[end].status_reason == "The scan used too few lines."
    K.remove_evidence!(kb, f, K.finding(kb, f).evidence[2].id; by = me)
    @test [e.kind for e in K.finding(kb, f).evidence] == ["paper", "task"]
    # Referred to as @ED-F1 in text: linked when it exists, suggested by the picker, shown to agents as it is.
    @test [(r.kind, r.target) for r in K.at_references("Builds on @ed-f1, not @ED-12.")] == [("finding", "ED-F1"), ("task", "ED-12")]
    K.note_task!(kb, t, "Concluded in @ED-F1; see also @ED-F9."; by = me)
    @test ("finding", "ED-F1") in [(l.kind, l.target) for l in K.task(kb, t).links] && !any(l -> l.target == "ED-F9", K.task(kb, t).links)
    @test any(m -> m.kind == "finding" && m.target == "ED-F2", K.at_reference_matches(kb, "classif"))
    @test K.plain_at_references("@[the scan](finding:ed-f1)") == "@ED-F1"
    # Where a finding is used: the task it came from lists it, a finding lists those building on it.
    @test [(x.ref, x.status) for x in K.task(kb, t).findings] == [(f, "accepted")]
    @test [(u.ref, u.relation) for u in K.finding(kb, f).used_by] == [(g, "builds_on"), (g, "contradicts")]
    @test occursin("## Findings from it", K.format_task(K.task(kb, t)))
    @test K.ref_project("ed-f1") == "ED" && K.ref_project("ED-12") == "ED"
    # Its sources: its evidence, then what its text cites that is not evidence; code in the project's codebase.
    K.update_finding!(kb, g; body = "Against @ED-F1, using @arXiv:2609.00001 and @[the scan](notebook:notebooks/papers/2609-00001/scan.jl), " *
                                    "@code:src/scan.jl#classify and @[Rowan](person:rowan@example.test).", by = me)
    src = K.finding_sources(kb, g)
    @test [(x.kind, x.target, x.evidence > 0, x.cited) for x in src] ==
          [("finding", "ED-F1", true, true), ("finding", "ED-F1", true, true), ("paper", "2609.00001", false, true),
           ("notebook", "notebooks/papers/2609-00001/scan.jl", false, true), ("code", "src/scan.jl#classify", false, true)]
    @test src[4].label == "the scan" && src[1].label == K.finding(kb, f).claim
    @test_throws "has no codebase" K.add_evidence!(kb, g; kind = "code", target = "src/scan.jl", by = me)
    K.add_evidence!(kb, g; kind = "notebook", target = "notebooks/papers/2609-00001/scan.jl", detail = Dict("cell" => "widths"), by = me)
    @test count(x -> x.kind == "notebook", K.finding_sources(kb, g)) == 1
    # Started from a task: the task is its first evidence.
    h = K.create_finding!(kb, "ED", "Edge scans need finer grids"; task = t, by = bot)
    @test [(e.kind, e.target) for e in K.finding(kb, h).evidence] == [("task", t)]
    @test [x.ref for x in K.waiting(kb).findings] == [h]                 # agents' drafts wait to be accepted
    # Searched by their words (kept by the index as they change), by reference, and by meaning.
    none = (_, _) -> Tuple{Int,String}[]
    found = K.search_findings(kb, "rotation transits"; meaning = none)
    @test [x.ref for x in found] == [f] && occursin("\x01", only(found).snippet)
    @test first(K.search_findings(kb, "see ed-f2"; meaning = none)).ref == g
    @test isempty(K.search_findings(kb, "rotation"; projects = ("XX",), meaning = none))
    @test isempty(K.search_findings(kb, "rotation"; status = "draft", meaning = none))
    K.update_finding!(kb, h; claim = "Edge scans need finer meshes", by = bot)
    @test [x.ref for x in K.search_findings(kb, "meshes"; meaning = none)] == [h] && isempty(K.search_findings(kb, "grids"; meaning = none))
    @test [x.ref for x in K.search_findings(kb, "unrelated words"; meaning = (kb, _) -> [(K.finding_id(kb, h), "f:0")])] == [h]
    @test Set(keys(K.finding_documents(kb))) == Set("f:$(K.finding_id(kb, x))" for x in (f, g, h))
    # Archived: kept, but out of the lists and searches until restored. Only a person archives one.
    @test_throws "Only a person" K.archive_finding!(kb, f; by = bot)
    K.archive_finding!(kb, f; by = me)
    @test !(f in [x.ref for x in K.findings(kb; project = "ED")]) && [x.ref for x in K.findings(kb; project = "ED", archived = true)] == [f]
    @test isempty(K.search_findings(kb, "rotation transits"; meaning = none)) && K.finding(kb, f).archived_by == "Rowan"
    K.archive_finding!(kb, f; restore = true, by = me)
    @test f in [x.ref for x in K.findings(kb; project = "ED")] && K.finding(kb, f).archived_at == ""
    # Deleted: only a draft nothing else cites, by a person, with its links from tasks.
    @test_throws "not a draft" K.delete_finding!(kb, f; by = me)
    @test_throws "Only a person" K.delete_finding!(kb, h; by = bot)
    K.add_evidence!(kb, g; kind = "finding", target = h, by = me)
    @test_throws "ED-F2 cites ED-F3" K.delete_finding!(kb, h; by = me)
    K.remove_evidence!(kb, g, last(K.finding(kb, g).evidence).id; by = me)
    K.note_task!(kb, t, "See @ED-F3."; by = me)
    K.delete_finding!(kb, h; by = me)
    @test_throws "No finding ED-F3" K.finding(kb, h)
    @test !any(l -> l.target == h, K.task(kb, t).links) && isempty(K.search_findings(kb, "meshes"; meaning = none))
    @test_throws "No task" K.create_finding!(kb, "ED", "Nothing"; task = "ED-99", by = bot)
    # Evidence named by an @-reference, the `@` optional, a paper with its page; with a note on what it shows.
    @test K.evidence_source("@arXiv:2609.00001#p5") == (; kind = "paper", target = "2609.00001", page = 5)
    @test K.evidence_source("2609.00001") == (; kind = "paper", target = "2609.00001", page = 0)
    @test K.evidence_source("ED-1").kind == "task" && K.evidence_source("@ed-f1").kind == "finding"
    @test K.evidence_source("@code:src/edge.jl#scan").kind == "code"
    @test_throws "Name one source" K.evidence_source("@ED-1 and @ED-F1")
    n = K.create_finding!(kb, "ED", "The scan disagrees with one paper"; by = me)
    e = K.add_evidence!(kb, n; source = "@arXiv:2609.00001#p7", relation = "contradicts", note = "Its Fig. 2 *disagrees*.", by = me)
    ev = only(x for x in K.finding(kb, n).evidence if x.id == e)
    @test (ev.kind, ev.target, ev.page, ev.relation, ev.note) == ("paper", "2609.00001", 7, "contradicts", "Its Fig. 2 *disagrees*.")
    # A paper's page lists the findings resting on it, in the projects its viewer sees.
    on = K.paper_findings(kb, "2609.00001"; projects = Set(["ED"]))
    @test (last(on).ref, last(on).page, last(on).relation, last(on).note) == (n, 7, "contradicts", "Its Fig. 2 *disagrees*.")
    @test isempty(K.paper_findings(kb, "2609.00001"; projects = Set(["XX"])))
    # Evidence that changes marks its finding for a second look, with what changed: a paper's new version,
    # a notebook changed, a finding it builds on contested. A person says it still holds, or asks an agent
    # to re-check it.
    K.execute!(kb, "UPDATE papers SET version = 'v1' WHERE doc_id = '2609.00001'")
    let
        nb = "notebooks/edge/scan.jl"
        mkpath(dirname(K.content_path(kb.config, nb))); write(K.content_path(kb.config, nb), "x = 1\n")
        up = K.create_finding!(kb, "ED", "The edge is ergodic"; by = me)
        held = K.create_finding!(kb, "ED", "The scan holds"; by = me, evidence = [(; kind = "paper", target = "2609.00001"),
                                 (; kind = "notebook", target = nb), (; kind = "finding", target = up)])
        K.check_findings!(kb)
        @test isempty(K.finding(kb, held).recheck)
        K.execute!(kb, "UPDATE papers SET version = 'v2' WHERE doc_id = '2609.00001'")
        write(K.content_path(kb.config, nb), "x = 2\n")
        K.update_finding!(kb, up; status = "accepted", by = me)
        K.update_finding!(kb, up; status = "contested", reason = "A counterexample.", by = me)
        K.check_findings!(kb)
        @test K.finding(kb, held).recheck == ["arXiv:2609.00001 has a new version, v2 (it was v1)", "$nb changed", "$up is contested"]
        @test held in [f.ref for f in K.waiting(kb).findings]
        t = K.task(kb, K.recheck_task!(kb, held; by = me))
        @test t.status == "ready" && t.assignee == "agent:Claude" && occursin("has a new version, v2", t.body)
        @test_throws "Only a person" K.keep_finding!(kb, held; by = bot)
        K.keep_finding!(kb, held; by = me)
        K.check_findings!(kb)
        @test isempty(K.finding(kb, held).recheck) && !(held in [f.ref for f in K.waiting(kb).findings])
        @test_throws "has not changed" K.recheck_task!(kb, held; by = me)
    end
    # A project's deletion takes its findings with it.
    K.delete_project!(kb, "ED")
    @test isempty(K.findings(kb)) && isempty(K.search_findings(kb, "rotation"; meaning = none))
end

@zset "a finding citing a record" begin
    kb = open_kb(temp_config(layers = Layer[]))
    try
        ada = K.person("Ada")
        K.create_project!(kb, "Pumps"; key = "PU", owner = nothing, by = ada)
        meeting(text) = (; key = "pump-test", title = "Pump test review", date = "2026-10-02", people = ["Ada", "Rowan"],
                           sections = ["Results" => text], projects = ["PU"])
        id, _ = put_record!(kb, "notes", meeting("Rowan reported the pump held three bar."); read = false)
        # A record is cited by its id, as evidence or in the text, and its version is its content's hash.
        @test only(K.at_references("As @$id said.")) == (; kind = "record", target = id, label = id)
        @test K.evidence_source("@$id") == (; kind = "record", target = id, page = 0)
        @test K.plain_at_references("See @[the review](record:$id).") == "See @$id (the review)."
        ref = K.create_finding!(kb, "PU", "The pump holds three bar"; body = "As reported in @$id.", by = ada,
                                evidence = [(; kind = "record", target = id, excerpt = "the pump held three bar")])
        f = K.finding(kb, ref)
        @test only(f.evidence).kind == "record"
        @test K.scalar(kb, "SELECT basis FROM finding_evidence") == K.record_row(kb, id).content_sha
        src = only(K.finding_sources(kb, ref))
        @test src.kind == "record" && src.label == "Pump test review, 2 October 2026" && src.cited
        @test only(K.paper_findings(kb, id; projects = ["PU"])).ref == ref
        @test only(K.findings_citing(kb, "record", id)).ref == ref
        # Named as a document, a record is still a record.
        K.add_evidence!(kb, ref; kind = "paper", target = id, note = "again", by = ada)
        @test all(e -> e.kind == "record", K.finding(kb, ref).evidence)
        @test_throws "No record rec-notes-none" K.add_evidence!(kb, ref; source = "@rec-notes-none", by = ada)
        # The picker offers the records the person may see.
        @test any(m -> m.kind == "record" && m.target == id, K.at_reference_matches(kb, "pump"))
        # Changed or gone, the finding is marked for a second look.
        put_record!(kb, "notes", meeting("Rowan reported the pump held two bar."); read = false)
        K.check_findings!(kb)
        @test K.finding(kb, ref).recheck == ["$id changed"]
        delete_record!(kb, id)
        K.check_findings!(kb)
        @test K.finding(kb, ref).recheck == ["$id is gone"]
    finally
        close(kb)
    end
end

@zset "deleting a project" begin
    # Other projects' links to its tasks go with it, so a project later given its key starts clean.
    kb = open_kb(temp_config(layers = Layer[]))
    me = K.Actor("Rowan", false)
    K.create_project!(kb, "Old"; key = "OLD", by = me); K.create_project!(kb, "Keep"; key = "KP", by = me)
    old = K.create_task!(kb, "OLD", "Gone"; by = me); keep = K.create_task!(kb, "KP", "Stays"; by = me)
    K.link_task!(kb, keep, "blocks", old; by = me); K.link_task!(kb, keep, "task", old; by = me)
    @test K.task(kb, old).blocked_by == [keep]
    K.delete_project!(kb, "OLD")
    K.create_project!(kb, "Old again"; key = "OLD", by = me)
    again = K.create_task!(kb, "OLD", "New"; by = me)
    @test again == old && isempty(K.task(kb, again).blocked_by) && isempty(K.task(kb, keep).links)
    close(kb)
end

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

@zset "site components" begin
    # The modules the site's components share, run by Node with the docs' packages (test/frontend/), and
    # the components' types, checked by vue-tsc (`npm run check` in docs/).
    root = dirname(@__DIR__)
    node = Sys.which("node")
    if node === nothing || !isdir(joinpath(root, "docs", "node_modules", "markdown-it"))
        @info "Skipping the site's component tests: they need Node and the docs' packages (npm install in docs/)"
    else
        out = IOBuffer()
        tests = ["test/frontend/" * f for f in readdir(joinpath(root, "test", "frontend")) if endswith(f, ".test.mjs")]
        ok = success(pipeline(Cmd(`$node --import ./test/frontend/register.mjs --test $tests`; dir = root);
                              stdout = out, stderr = out))
        ok || print(String(take!(out)))
        @test ok
        tsc = joinpath(root, "docs", "node_modules", "vue-tsc", "bin", "vue-tsc.js")
        if isfile(tsc)
            out = IOBuffer()
            ok = success(pipeline(Cmd(`$node $tsc --noEmit -p tsconfig.json`; dir = joinpath(root, "docs")); stdout = out, stderr = out))
            ok || print(String(take!(out)))
            @test ok
        else
            @info "Skipping the components' type check: it needs vue-tsc (npm install in docs/)"
        end
    end
end

@zset "figures in both themes" begin
    RGB, Oklab = K.RGB, K.Oklab
    lab(c) = convert(Oklab, c)
    # A figure drawn on white: black text, a red line, and a colormap with a black label on it.
    W, B, R = RGB(1.0, 1.0, 1.0), RGB(0.0, 0.0, 0.0), RGB(0.85, 0.1, 0.1)
    img = fill(W, 120, 160)
    img[10:14, 10:60] .= B                                   # text
    img[30:31, 10:150] .= R                                  # a red line
    for i in 50:110, j in 80:150                             # a colormap, with a label on it
        img[i, j] = RGB((j - 80) / 70, 0.3, 1 - (j - 80) / 70)
    end
    img[70:74, 90:100] .= B
    dir = mktempdir()
    src = joinpath(dir, "fig.png")
    K.PNGFiles.save(src, img)
    t = K.theme_figures(src)
    @test t == (; light = src, dark = joinpath(dir, "fig-dark.png")) && isfile(t.dark)
    dark = K.PNGFiles.load(t.dark)
    near(c, d) = abs(lab(c).l - d.l) < 0.03
    @test near(dark[1, 1], K.THEME_COLORS.dark.bg)            # white: the dark theme's background
    @test near(dark[12, 30], K.THEME_COLORS.dark.fg)          # black text: its text
    @test abs(K.chroma(lab(dark[30, 80])) - K.chroma(lab(R))) < 0.03 && lab(dark[30, 80]).l >= K.DARK_MIN_L - 0.01
    same(a, b) = all(abs(Float64(f(a)) - Float64(f(b))) <= 2 / 255 for f in (K.Colors.red, K.Colors.green, K.Colors.blue))
    @test same(dark[90, 120], img[90, 120]) && same(dark[60, 145], img[60, 145])   # the colormap as it was
    @test lab(dark[72, 95]).l < 0.2                           # and the label on it, still black
    # Kept, and made again when the figure changes.
    made = mtime(t.dark)
    sleep(1.1); K.theme_figures(src)
    @test mtime(t.dark) == made
    sleep(1.1); K.PNGFiles.save(src, img); K.theme_figures(src)
    @test mtime(t.dark) > made

    # A figure drawn on dark gets a copy for the light theme; one drawn on neither (a photograph) none.
    dsrc = joinpath(dir, "dark.png")
    K.PNGFiles.save(dsrc, dark)
    d = K.theme_figures(dsrc)
    @test d == (; light = joinpath(dir, "dark-light.png"), dark = dsrc)
    light = K.PNGFiles.load(d.light)
    @test lab(light[1, 1]).l > 0.97 && lab(light[12, 30]).l < 0.45
    photo = joinpath(dir, "photo.png")
    K.PNGFiles.save(photo, [RGB(rand(), rand(), rand()) for _ in 1:60, _ in 1:60])
    @test K.theme_figures(photo) === nothing && !isfile(joinpath(dir, "photo-dark.png"))
    @test K.image_size(src) == (160, 120)
    # A WebP figure's copy for the other theme is WebP too.
    wsrc = joinpath(dir, "fig-w.webp")
    K.save_image(wsrc, img)
    tw = K.theme_figures(wsrc)
    @test tw == (; light = wsrc, dark = joinpath(dir, "fig-w-dark.webp")) && K.image_size(tw.dark) == (160, 120)
    @test near(K.load_image(tw.dark)[1, 1], K.THEME_COLORS.dark.bg) && near(K.load_image(tw.dark)[12, 30], K.THEME_COLORS.dark.fg)
end

@zset "a paper's pages as images" begin
    # Sizes from `mutool pages`: the crop box where there is one, turned with the page.
    out = """
    <page pagenum="2">
    <MediaBox l="0" b="0" r="612" t="792" />
    </page>
    <page pagenum="3">
    <MediaBox l="0" b="0" r="612" t="792" />
    <CropBox l="10" b="20" r="560" t="770" />
    <Rotate v="90" />
    </page>
    """
    @test K.page_bounds(out) == [(page = 2, width = 612.0, height = 792.0), (page = 3, width = 750.0, height = 550.0)]
    @test K.page_step.((100, 800, 801, 1600, 5000)) == (800, 800, 1200, 1600, 2000)

    dir = mktempdir()
    write(joinpath(dir, "p.txt"), "%%MediaBox 0 0 612 792\n%%Font F1 Helvetica\nBT /F1 24 Tf 72 700 Td (A page.) Tj ET\n")
    pdf = joinpath(dir, "p.pdf")
    run(`$MUTOOL create -o $pdf $(joinpath(dir, "p.txt"))`)
    withenv("XDG_CACHE_HOME" => mktempdir()) do
        c = temp_config()
        f = K.draw_page(c, pdf, 1; width = 700)
        @test endswith(f, "-p1-w800.webp") && (s = K.image_size(f); s[1] == 800 && abs(s[2] - 800 * 792 / 612) < 1)
        # Kept: asked for again, it is not drawn again.
        t = mtime(f)
        @test K.draw_page(c, pdf, 1; width = 750) == f && mtime(f) == t
        # For the dark theme, the paper is the theme's background.
        d = K.draw_page(c, pdf, 1; width = 700, theme = "dark")
        @test d == replace(f, ".webp" => "-dark.webp") && (px = K.RGB{Float64}(K.load_image(d)[5, 5]); bg = K.convert(K.RGB{Float64}, K.THEME_COLORS.dark.bg);
             all(abs.((px.r - bg.r, px.g - bg.g, px.b - bg.b)) .< 0.02))
        @test_throws "No page 9" K.draw_page(c, pdf, 9)
    end
end

@zset "backups" begin
    D = K.Dates
    root = mktempdir()
    conf = joinpath(root, "conf", "config.toml")
    mkpath(dirname(conf))
    write(conf, "data_dir = \"../data\"\n[backup]\nkeep_all_hours = 2\nkeep_half_daily_days = 1\nkeep_daily_days = 3\n")
    write(joinpath(root, "conf", "a_secret"), "s3cret")
    unreadable = joinpath(root, "conf", "someone_elses")
    write(unreadable, "x"); Sys.isunix() && chmod(unreadable, 0o000)
    withenv("ZEMI_CONFIG" => conf) do
        c = K.validate(K.load_config())
        # Beside the data folder by default, never in it.
        @test K.backup_dir(c) == joinpath(root, "data.backups")
        @test_throws "in the data folder" K.validate(K.with_config(c; backup = K.BackupConfig(dir = joinpath(c.data_dir, "b"))))
        @test_throws "every_hours" K.validate(K.with_config(c; backup = K.BackupConfig(every_hours = 0)))
        kb = K.open_kb(c)
        try
            mkpath(joinpath(c.data_dir, "pdfs")); write(joinpath(c.data_dir, "pdfs", "a.pdf"), "A"^100)
            mkpath(joinpath(c.data_dir, "media", "m")); write(joinpath(c.data_dir, "media", "m", "up.png"), "png")
            mkpath(c.content_dir); write(joinpath(c.content_dir, "page.md"), "# Page")
            K.execute!(kb, "INSERT INTO kv VALUES ('probe', 'then')")
            t0 = D.DateTime(2026, 3, 1)
            @test K.backup_due(c; at = t0)
            s1 = K.snapshot!(c; at = t0)
            @test !K.backup_due(c; at = t0 + D.Minute(30)) && K.backup_due(c; at = t0 + D.Hour(1))
            s2 = K.snapshot!(c; at = t0 + D.Hour(1))
            # An unchanged file is linked to the last snapshot's copy; a changed one copied anew.
            # The config folder is in it, but for a file the service can't read.
            Sys.isunix() && @test "a_secret" in K.packed_names(s1) && !("someone_elses" in K.packed_names(s1))
            @test stat(joinpath(s1, "files", "pdfs", "a.pdf")).inode == stat(joinpath(s2, "files", "pdfs", "a.pdf")).inode
            write(joinpath(c.data_dir, "pdfs", "a.pdf"), "B"^100)
            s3 = K.snapshot!(c; at = t0 + D.Hour(2))
            @test read(joinpath(s3, "files", "pdfs", "a.pdf"), String) == "B"^100 && read(joinpath(s2, "files", "pdfs", "a.pdf"), String) == "A"^100
            # The backups are for their owner alone: the config's secrets are in them.
            Sys.isunix() && @test filemode(K.backup_dir(c)) & 0o077 == 0
            # Without the files, only uploads are copied.
            s4 = K.snapshot!(K.with_config(c; backup = K.BackupConfig(files = false)); keep = "uploads-only")
            @test readdir(joinpath(s4, "files")) == ["media"]
            @test_throws "already" K.snapshot!(c; keep = "uploads-only")
            @test_throws "min_free_gb" K.snapshot!(K.with_config(c; backup = K.BackupConfig(min_free_gb = 1e9)); keep = "full")
            # Thinning, as of four days on: two hours of every snapshot, a day of one per 12 hours, three of one a day.
            for h in 3:4*24
                K.snapshot!(c; at = t0 + D.Hour(h))
            end
            gone = K.thin_backups!(c; at = t0 + D.Hour(4*24))
            left = sort([b.at for b in K.backups(c) if !b.kept])
            @test length(gone) == 4*24 + 1 - length(left)
            @test count(t -> t0 + D.Hour(4*24) - t < D.Hour(2), left) == 2                    # every one of the last two hours
            @test all(t -> t0 + D.Hour(4*24) - t < D.Day(3), left)                             # none older than three days
            @test count(t -> D.Hour(2) <= t0 + D.Hour(4*24) - t < D.Day(1), left) <= 3          # one per 12 hours within a day
            @test any(b -> b.kept, K.backups(c))                                           # kept ones stay
            # Past max_gb the oldest go, all but the latest.
            K.thin_backups!(K.with_config(c; backup = K.BackupConfig(max_gb = 1e-9)); at = t0 + D.Hour(4*24))
            @test length([b for b in K.backups(c) if !b.kept]) == 1
            # Restoring puts back the database, the content and the files, keeping what was there first.
            K.snapshot!(c; keep = "before-change")
            K.execute!(kb, "UPDATE kv SET value = 'now' WHERE key = 'probe'")
            rm(joinpath(c.content_dir, "page.md"))
            write(joinpath(c.data_dir, "media", "m", "later.png"), "later")
            close(kb)
            before = K.restore_backup!(c, "before-change")
            @test startswith(before, "before-restore-")
            kb = K.open_kb(c)
            @test K.scalar(kb, "SELECT value FROM kv WHERE key = 'probe'") == "then"
            @test read(joinpath(c.content_dir, "page.md"), String) == "# Page"
            @test readdir(joinpath(c.data_dir, "media", "m")) == ["up.png"]
            @test read(joinpath(c.data_dir, "pdfs", "a.pdf"), String) == "B"^100
            @test_throws "No snapshot" K.restore_backup!(c, "nothing-by-this-name")
            K.delete_backup!(c, "uploads-only")
            @test !any(b -> b.name == "uploads-only", K.backups(c))
            st = K.backup_json(c)
            @test st["enabled"] && st["dir"] == K.backup_dir(c) && st["kept"] == length([b for b in K.backups(c) if b.kept])
        finally
            close(kb)
        end
    end
end

@zset "the vectors' snapshots" begin
    D = K.Dates
    qdrant, colls, qport = standin_qdrant()
    # An embedding service that gives every text the same vector: what re-embedding asks it for.
    eport = 19000 + rand(0:999)
    embedded = Ref(0)
    embedder = K.HTTP.serve!("127.0.0.1", eport) do req
        input = K.JSON.parse(String(req.body))["input"]
        embedded[] += length(input)
        K.HTTP.Response(200, K.JSON.json(Dict("data" => [Dict("index" => i - 1, "embedding" => [0.5, -0.25, 1.0]) for i in eachindex(input)])))
    end
    saved = qdrant_state()
    K.Qdrant.use!("http://127.0.0.1:$qport")
    try
        ENV["ZEMI_TEST_EMBED_KEY"] = "k"
        layer = Layer(; name = "chunk-t", model = "m", unit = :chunk, url = "http://127.0.0.1:$eport/v1", key = "env:ZEMI_TEST_EMBED_KEY")
        c = temp_config(qdrant_url = "http://127.0.0.1:$qport", layers = [layer])
        kb = open_kb(c)
        add_papers!(kb, ["2609.00001"])
        head(t) = K.Piece(:heading, 1, (0.0, 0.0, 0.0, 0.0), t, 1, 1, "")
        body(t) = K.Piece(:paragraph, 1, (0.0, 0.0, 0.0, 0.0), t, 1, 0, "")
        K.store_parse!(kb, "2609.00001", K.ParsedPaper(1, [head("1. Body"), body("Corals feed on plankton at night.")],
                                                       [K.Section(1, 1, "1", "1. Body", "1. Body", 1, 1)]))
        n = K.embed_paper!(kb, layer, "2609.00001")
        coll = K.collection_name(c, layer)
        @test n > 0 && length(colls[coll]) == n && isempty(K.missing_vectors(kb))
        # A snapshot of each collection, kept beside the backups with what it holds.
        @test K.vectors_due(c)
        dir = K.vectors!(c)
        snap = only(K.vector_snapshots(c))
        @test isfile(joinpath(dir, "$coll.snapshot.zst")) && snap.layers["chunk-t"]["points"] == n && snap.bytes > 0
        @test !K.vectors_due(c) && K.vectors_due(c; at = D.now(D.UTC) + D.Hour(25))
        @test K.vectors_json(c)["count"] == 1 && K.vectors_json(c)["latest"] == snap.stamp
        # Qdrant losing them is seen, and the snapshot puts them back.
        empty!(colls[coll])
        @test only(K.missing_vectors(kb)) == (; layer = "chunk-t", recorded = n, held = 0)
        @test only(K.restore_vectors!(c)) == (; layer = "chunk-t", collection = coll, points = n)
        @test isempty(K.missing_vectors(kb))
        # Without a snapshot (after losing the machine), they are made again from the database's texts.
        delete!(colls, coll)
        @test only(K.missing_vectors(kb)).held == 0
        before = embedded[]
        r = K.reembed!(kb)
        @test r.layers == ["chunk-t"] && r.units == n && embedded[] - before == n && length(colls[coll]) == n && isempty(K.missing_vectors(kb))
        # At a start on a Qdrant that lost them: the snapshot puts back what it held, and what was
        # embedded after it is embedded again, alone.
        add_papers!(kb, ["2609.00002"])
        K.store_parse!(kb, "2609.00002", K.ParsedPaper(1, [head("1. Body"), body("Sponges filter water all day.")],
                                                       [K.Section(1, 1, "1", "1. Body", "1. Body", 1, 1)]))
        m = K.embed_paper!(kb, layer, "2609.00002")
        delete!(colls, coll)
        before = embedded[]
        back = K.bring_back_vectors!(kb)
        @test back.restored == ["chunk-t"] && back.filled.layers == ["chunk-t"] && back.filled.units == m && embedded[] - before == m
        @test length(colls[coll]) == n + m && isempty(K.missing_vectors(kb))
        @test isempty(K.bring_back_vectors!(kb).restored) && embedded[] - before == m          # nothing missing, nothing done
        # The tasks' and findings' vectors, which no snapshot holds, are embedded again whole once Qdrant lost them.
        docs = Dict("t:1" => (1, "Count the corals"), "e:2" => (1, "Counted forty on the reef"))
        tcoll = "zemi_test_tasks_chunk-t"
        @test K.embed_documents!(kb, layer, tcoll, docs, k -> true, "task") == 2
        @test K.embed_documents!(kb, layer, tcoll, docs, k -> true, "task") == 0
        delete!(colls, tcoll)
        @test K.embed_documents!(kb, layer, tcoll, docs, k -> true, "task") == 2 && length(colls[tcoll]) == 2
        # A changed snapshot is refused; only the latest vectors_keep are kept.
        f = joinpath(dir, "$coll.snapshot.zst")
        write(f, read(f)[1:end-1])
        @test_throws "SHA-256 differs" K.restore_vectors!(c)
        K.snapshot_vectors!(c; at = D.now(D.UTC) + D.Day(1))
        K.snapshot_vectors!(c; at = D.now(D.UTC) + D.Day(2))
        @test length(K.vector_snapshots(c)) == 2 && !isdir(dir)
        # One that would leave less than min_free_gb free is skipped, and says so.
        tight = K.with_config(c; backup = K.BackupConfig(min_free_gb = 1e6))
        @test K.snapshot_vectors!(tight) === nothing && occursin("GB free", K.VECTORS_STATE[].skipped)
        close(kb)
    finally
        K.VECTORS_STATE[] = (; ok_at = "", seconds = 0.0, error = "", error_at = "", skipped = "")
        restore_qdrant!(saved)
        close(qdrant); close(embedder)
    end
end

@zset "backups off this machine" begin
    D = K.Dates
    # Sealing: what is sealed opens only with its key, as the object it was sealed as, unchanged.
    k = rand(UInt8, 32)
    sealed = K.seal(k, "snapshots/x/state", Vector{UInt8}("tides"))
    @test String(K.unseal(k, "snapshots/x/state", sealed)) == "tides" && !occursin("tides", String(copy(sealed)))
    @test_throws "Could not decrypt" K.unseal(k, "snapshots/y/state", sealed)
    @test_throws "Could not decrypt" K.unseal(rand(UInt8, 32), "snapshots/x/state", sealed)
    @test_throws "Could not decrypt" K.unseal(k, "snapshots/x/state", (b = copy(sealed); b[end] ⊻= 0x01; b))
    @test K.aes128gcm(zeros(UInt8, 16), zeros(UInt8, 12), UInt8[]) == K.aes_gcm_seal(zeros(UInt8, 16), zeros(UInt8, 12), UInt8[])

    root = mktempdir()
    conf = joinpath(root, "conf", "config.toml")
    mkpath(dirname(conf))
    shelf = joinpath(root, "offsite")
    mkpath(joinpath(root, "etc")); write(joinpath(root, "etc", "site.conf"), "serve the site")
    write(conf, """data_dir = "../data"
                   [backup]
                   include = ["../etc"]
                   [backup.offsite]
                   store = "dir:$shelf"
                   key = "file:backup_key"
                   keep_days = 3
                   """)
    withenv("ZEMI_CONFIG" => conf) do
        c = K.load_config()
        @test c.backup.include == [joinpath(root, "etc")] && c.backup.offsite.key == "file:" * joinpath(root, "conf", "backup_key")
        # A copy holds the config's secrets: none leaves without a key.
        @test_throws "needs a key" K.validate(K.with_config(c; backup = K.BackupConfig(offsite = K.OffsiteConfig(store = c.backup.offsite.store))))
        keyfile = K.new_offsite_key!(joinpath(root, "conf", "backup_key"))
        @test occursin(r"^[0-9a-f]{64}\n$", read(keyfile, String))
        Sys.isunix() && @test filemode(keyfile) & 0o077 == 0
        @test_throws "already" K.new_offsite_key!(keyfile)
        c = K.validate(c)
        kb = K.open_kb(c)
        try
            mkpath(joinpath(c.data_dir, "pdfs")); write(joinpath(c.data_dir, "pdfs", "a.pdf"), "A"^100)
            mkpath(joinpath(c.data_dir, "media", "m")); write(joinpath(c.data_dir, "media", "m", "up.png"), "png")
            K.execute!(kb, "INSERT INTO kv VALUES ('probe', 'then')")
            t0 = D.now(D.UTC) - D.Day(5)
            s1 = K.snapshot!(c; at = t0)
            @test "site.conf" in K.packed_names(s1)                                       # what [backup] include names
            @test K.send_offsite!(c; snap = s1).sent == 2
            # The store holds nothing readable: neither what the files say nor what they are called.
            stored = [joinpath(d, f) for (d, _, fs) in walkdir(shelf) for f in fs]
            @test !any(f -> occursin("AAAA", read(f, String)) || occursin("a.pdf", f) || occursin("png", read(f, String)), stored)
            # A later copy sends only the files the store lacks.
            rm(joinpath(c.data_dir, "pdfs", "a.pdf")); write(joinpath(c.data_dir, "pdfs", "b.pdf"), "B"^50)
            s2 = K.snapshot!(c; at = t0 + D.Day(4))
            said = String[]
            @test K.send_offsite!(c; snap = s2, progress = m -> push!(said, m)).sent == 1
            # It says how far it has got as it goes, and leaves no word of a copy under way once done.
            @test !isempty(said) && all(m -> startswith(m, "Copying $(basename(s2)) off this machine:"), said) &&
                  occursin("of 1 files", first(said)) && K.sending_offsite(c) === nothing
            # A copy another process is sending is shown, and a second is refused meanwhile.
            other = run(`sleep 30`; wait = false)
            try
                K.write_atomic(K.offsite_progress_file(c), K.JSON.json(Dict("pid" => getpid(other), "stamp" => basename(s2),
                    "started" => time() - 10, "phase" => "files", "files_done" => 1, "files_total" => 4,
                    "bytes_done" => 5_000_000, "bytes_total" => 20_000_000)))
                @test occursin("5.0 of 20.0 MB, 1 of 4 files", K.offsite_json(c)["sending"])
                @test_throws "being sent already" K.send_offsite!(c; snap = s2)
            finally
                kill(other); wait(other)
            end
            @test K.sending_offsite(c) === nothing && isempty(K.offsite_json(c)["sending"])     # its process gone
            @test K.send_offsite!(c; snap = s2, progress = m -> push!(said, m)) == (; stamp = basename(s2), sent = 0)   # sent already
            @test [x.stamp for x in K.offsite_copies(c)] == basename.([s2, s1]) && all(x -> x.complete, K.offsite_copies(c))
            # Past keep_days a copy goes (the latest stays whatever its age), and then the files no copy names.
            store = K.offsite_store(c)
            @test K.thin_offsite!(c; at = D.now(D.UTC) + D.Day(2)) == [basename(s1)]
            @test length(K.list_objects(store, "files/")) == 2 && [x.stamp for x in K.offsite_copies(c)] == [basename(s2)]
            # The check fetches the latest whole, with the key, and finds its database intact.
            fetched = String[]
            @test K.check_offsite(c; full = true, progress = m -> push!(fetched, m)).stamp == basename(s2) && K.check_offsite(c).files == 2
            @test !isempty(fetched) && all(m -> startswith(m, "Fetching $(basename(s2)):"), fetched)
            # Without full, the store's own hashes of every object give the copy's digest; nothing is downloaded
            # but a sample. One object changed, or gone, fails it.
            quick = K.check_offsite(c; sample = 1)
            @test quick.fetched == 1 && length(quick.digest) == 64 && quick.digest == K.TOML.parse(String(K.unseal(K.offsite_data_key(c, store),
                      "snapshots/$(basename(s2))/done", K.read_object(store, "snapshots/$(basename(s2))/done"))))["digest"]
            one = first(k for k in K.list_objects(store, "files/"))
            saved = K.read_object(store, one)
            K.write_object!(store, one, saved[1:end-1])
            @test_throws "not what was sent" K.check_offsite(c)
            K.delete_object!(store, one)
            @test_throws "missing from the store" K.check_offsite(c)
            K.write_object!(store, one, saved)
            @test K.check_offsite(c).stamp == basename(s2)
            # A recovery passphrase opens the copies too; another passphrase or another key opens nothing.
            @test !K.has_offsite_recovery(store)
            @test_throws "no recovery passphrase" K.check_offsite(c; passphrase = "tidal flats at dawn")
            @test_throws "12 characters" K.set_offsite_recovery!(c, "short")
            K.set_offsite_recovery!(c, "tidal flats at dawn")
            @test K.has_offsite_recovery(store) && K.check_offsite(c; passphrase = "tidal flats at dawn").files == 2
            @test_throws "not the store's recovery passphrase" K.check_offsite(c; passphrase = "tidal flats at dusk")
            other = K.with_config(c; backup = K.BackupConfig(offsite = K.OffsiteConfig(store = c.backup.offsite.store,
                                                              key = "file:" * K.new_offsite_key!(joinpath(root, "other_key")))))
            @test_throws "not the key this store's copies were made with" K.check_offsite(other)
            # The service sends one every every_hours.
            @test K.offsite_due(c)
            K.offsite!(c)
            @test !K.offsite_due(c) && K.offsite_due(c; at = D.now(D.UTC) + D.Hour(25))
            st = K.backup_json(c)["offsite"]
            @test st["enabled"] && st["where"] == shelf && st["count"] == 1 && isempty(st["error"])
            # The same through an S3-compatible bucket.
            s3 = standin_s3(Dict("key" => "secret"))
            try
                creds = joinpath(root, "conf", "r2.toml")
                write(creds, "access_key_id = \"key\"\nsecret_access_key = \"secret\"\n")
                cs = K.with_config(c; backup = K.BackupConfig(offsite = K.OffsiteConfig(key = c.backup.offsite.key,
                        store = K.StoreConfig(store = "s3", endpoint = s3.endpoint, bucket = "bucket", prefix = "kb", credentials = creds))))
                @test K.send_offsite!(cs; snap = s2).sent == 2 && K.check_offsite(cs).stamp == basename(s2)
            finally
                close(s3.server)
            end
        finally
            close(kb)
        end
        # What [backup] include names is put back only when asked.
        rm(joinpath(root, "etc", "site.conf"))
        latest = basename(K.latest_snapshot(c))
        K.restore_backup!(c, latest)
        @test !isfile(joinpath(root, "etc", "site.conf"))
        K.restore_backup!(c, latest; included = true)
        @test read(joinpath(root, "etc", "site.conf"), String) == "serve the site"
    end
    # A new machine: an empty data folder and a config naming only the store, put back from the store
    # alone with the passphrase, config folder and all.
    root2 = mktempdir()
    conf2 = joinpath(root2, "conf", "config.toml")
    mkpath(dirname(conf2))
    write(conf2, "data_dir = \"../data\"\n[backup.offsite]\nstore = \"dir:$shelf\"\nkey = \"file:backup_key\"\n")
    withenv("ZEMI_CONFIG" => conf2) do
        c2 = K.validate(K.load_config())
        latest = first(K.offsite_copies(c2)).stamp
        @test_throws "no key file" K.restore_offsite!(c2, latest)                           # its key is not here
        @test K.restore_offsite!(c2, latest; passphrase = "tidal flats at dawn", config_files = true) == ""
        kb2 = K.open_kb(c2)
        try
            @test K.scalar(kb2, "SELECT value FROM kv WHERE key = 'probe'") == "then"
            @test read(joinpath(c2.data_dir, "pdfs", "b.pdf"), String) == "B"^50 && !isfile(joinpath(c2.data_dir, "pdfs", "a.pdf"))
            @test read(joinpath(c2.data_dir, "media", "m", "up.png"), String) == "png"
            @test isfile(joinpath(root2, "conf", "backup_key"))                                # the key came back with the config
            # Readable by their owner alone, as they were: the config folder's files and the data folder's keys.
            Sys.isunix() && @test all(f -> filemode(joinpath(root2, "conf", f)) & 0o077 == 0, readdir(joinpath(root2, "conf"))) &&
                                  filemode(joinpath(root2, "conf")) & 0o077 == 0
        finally
            close(kb2)
        end
    end
end

@zset "what others changed on a board" begin
    kb = open_kb(temp_config())
    ada, bea = K.person("Ada"), K.person("Bea")
    helper = K.agent("Claude for Ada"; id = "Ada")
    K.create_project!(kb, "Wetlands"; key = "WE", owner = nothing, by = ada)
    mine = K.create_task!(kb, "WE", "Ada's own"; status = "ready", by = ada)
    beas = K.create_task!(kb, "WE", "Bea's"; status = "ready", by = ada)
    K.update_task!(kb, beas; title = "Bea's, retitled", by = bea)
    helped = K.create_task!(kb, "WE", "Helped"; status = "ready", by = ada)
    K.note_task!(kb, helped, "Started."; kind = "progress", by = helper)
    # For Ada: what Bea and Ada's own agent changed, not what Ada did.
    @test sort(collect(keys(K.changed_by_others(kb, "WE", "Ada")))) == sort([beas, helped])
    @test K.changed_by_others(kb, "WE", "Ada")[beas].who == "Bea" && K.changed_by_others(kb, "WE", "Ada")[helped].who == "Claude for Ada"
    @test sort(collect(keys(K.changed_by_others(kb, "WE", "Bea")))) == sort([mine, beas, helped])
    # Only within the days asked for.
    K.execute!(kb, "UPDATE task_events SET at = '2020-01-01T00:00:00Z'")
    @test isempty(K.changed_by_others(kb, "WE", "Ada"))
    close(kb)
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

@zset "persistent ingestion history" begin
    c = temp_config(layers = Layer[])
    kb = open_kb(c)
    id = add_codebase!(kb, mktempdir(); name = "Reef")
    caller = K.local_caller(kb)
    job = K.start_job("Read reef"; ids = [id]) do _
        ingest!(kb, [id]; classify = false)
    end
    wait(job)
    @test job.status == :done && only(job.result).ok
    close(kb)
    kb = open_kb(c)
    try
        a = only(K.ingest_history(kb, caller; doc_id = id))
        @test a.document == id && a.job == job.id
        @test [e.detail["stage"] for e in a.events] == ["read", "done"]
        response = K.respond_local(kb, K.HTTP.Request("GET", "/api/ops/ingestions?run=$(a.run)"))
        @test response.status == 200 && only(K.JSON.parse(String(response.body)))["attempt"] == a.attempt
        previous = K._KB[]
        try
            K._KB[] = kb
            @test only(K.JSON.parse(K.ingest_history_tool(; doc_id = id)))["attempt"] == a.attempt
        finally
            K._KB[] = previous
        end
        @test isempty(ingest!(kb, [id]; cancelled = () -> true, classify = false))
        b = only(K.ingest_history(kb, caller; limit = 1))
        @test b.run != a.run && only(b.events).detail["stage"] == "cancelled"
        @test only(K.ingest_history(kb, caller; before = b.cursor)).attempt == a.attempt
        @test only(K.ingest_history(kb, caller; run = a.run)).attempt == a.attempt
        failed = only(ingest!(kb, [id]; classify = false, on_read = _ -> error("test callback failed")))
        @test !failed.ok
        failure = last(only(K.ingest_history(kb, caller; limit = 1)).events).detail
        @test failure["stage"] == "failed" && occursin("test callback failed", failure["error"])

        s = Summarizer(; name = "test-writer", model = "test-model")
        marker = K.summary_usage_marker(kb, id, s)
        K.save_summary!(kb, K.paper_id(kb, id), "p:$id", s, "first", "first", 20, 6, 0, 319)
        counts = K.ingest_summary_usage(kb, id, s, marker)
        @test (counts.input, counts.output, counts.summaries) == (20, 6, 1)
        @test (counts.cache_read, counts.cache_creation) == (0, 319)
        marker = K.summary_usage_marker(kb, id, s)
        @test K.ingest_summary_usage(kb, id, s, marker).input === nothing
        K.save_summary!(kb, K.paper_id(kb, id), "p:$id", s, "second", "second", 0, missing)
        counts = K.ingest_summary_usage(kb, id, s, marker)
        @test counts.input === 0 && counts.output === counts.cache_read === counts.cache_creation === nothing

        K.execute!(kb, "UPDATE papers SET access = 'private' WHERE doc_id = ?", (id,))
        viewer = K.Caller(nothing, "Viewer", "", Set(["audit.view"]), :token, nothing)
        @test isempty(K.ingest_history(kb, viewer; doc_id = id))
    finally
        close(kb)
    end
end

@zset "ingestion history retention" begin
    path = joinpath(mktempdir(), "config.toml")
    @test K.load_config(path).ingestion_history_days == 90
    write(path, "data_dir = 'data'\n[ingestion]\nhistory_days = 2\n")
    kb = open_kb(K.load_config(path))
    try
        setting = only(s for s in K.settings_json(kb)["settings"] if s["key"] == "ingestion.history_days")
        @test setting["value"] == 2
        @test_throws "history_days" K.save_settings!(kb, Dict("ingestion.history_days" => -1); path)
        @test K.load_config(path).ingestion_history_days == 2

        at = K.parse_iso("2026-08-15T08:30:00Z")
        expired = "2026-08-13T08:29:59Z"
        boundary = "2026-08-13T08:30:00Z"
        record(at, action, target, stage) = K.execute!(kb,
            "INSERT INTO audit (at, who, action, target, detail) VALUES (?, 'test', ?, ?, ?)",
            (at, action, target, K.JSON.json((; stage))))
        stages = ["done", "warning", "failed", "interrupted", "cancelled"]
        for stage in [stages; "active"; "recent"]
            record(expired, "ingest.started", stage, "started")
            record(expired, "ingest.stage", stage, "read")
        end
        for stage in stages
            record(expired, "ingest.stage", stage, stage)
        end
        record(boundary, "ingest.stage", "recent", "done")
        record(expired, "settings.change", "failed", "done")
        rows() = K.query(kb, "SELECT target, action FROM audit ORDER BY id")
        old = rows()
        K.save_settings!(kb, Dict("ingestion.history_days" => 0); path)
        K.prune_ingest_history!(kb; at)
        @test rows() == old
        K.save_settings!(kb, Dict("ingestion.history_days" => 2); path)
        kept = filter(r -> r.target in ("active", "recent") || r.action == "settings.change", old)
        K.prune_ingest_history!(kb; at)
        @test rows() == kept
        K.prune_ingest_history!(kb; at)
        @test rows() == kept

        record("2000-01-01T00:00:00Z", "ingest.stage", "old-failure", "failed")
        id = add_codebase!(kb, mktempdir(); name = "Reef")
        @test only(ingest!(kb, [id]; classify = false, layers = Layer[])).ok
        @test !any(r -> r.target == "old-failure", rows())
    finally
        close(kb)
    end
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
