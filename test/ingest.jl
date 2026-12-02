# Taking papers in: arXiv's feeds, the watch, uploads, DOIs, the paper of the day and the ingestion history.
# Each testset is a statement of the file (see runtests.jl).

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
    # History is newest first, then relevance within the same second.
    K.execute!(kb, """UPDATE watch SET taken_at = CASE WHEN relevance = 1 THEN '2026-10-10T10:00:01Z'
                        ELSE '2026-10-10T10:00:00Z' END WHERE taken IS NOT NULL""")
    @test [(t.id, t.taken, t.read) for t in K.watch_taken(kb)][1:3] ==
          [("2610.00013", "recorded", false), ("2610.00011", "read", false), ("2610.00012", "read", false)]
    @test isempty(K.take_watched!(kb; read_in_full = (ids, _) -> error("again"), record = ids -> error("again")).read)   # each once
    # Taken in, they are still the paper of the day's candidates; their pages say how they came.
    @test [c.id for c in K.daily_candidates(kb)][1:2] == ["2610.00011", "2610.00012"]
    K.execute!(kb, "UPDATE papers SET metadata_at = ?, title = 'Paper 2610.00011' WHERE doc_id = '2610.00011'", (K.now_iso(),))
    post = only(K.paper_json(K.site_paper(kb, "2610.00011"; related = false))["posts"])
    @test (post["where"], post["rating"], post["reason"]) == ("Added from the paper watch", "central", "The group's own question.")
    @test K.watch_taken_json(kb)[1]["slug"] == K.page_slug("2610.00013")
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

@zset "automatic watch reading budget" begin
    c = temp_config(layers = Layer[], watch_daily_reads = 1, watch_weekly_reads = 2)
    kb = open_kb(c)
    for (id, rating) in [("2610.00001", 2), ("2610.00002", 3)]
        K.execute!(kb, """INSERT INTO watch (doc_id, title, authors, abstract, published, category, score,
            nearest, found_at, relevance) VALUES (?, ?, '[]', '', '2001-01-01', '', 1, '[]', ?, ?)""", (id, id, K.now_iso(), rating))
    end
    monday = K.Date(2026, 11, 23)
    take(day) = K.take_watched!(kb; today = () -> day, read_in_full = (ids, step) -> true, record = ids -> nothing)
    @test take(monday) == (; read = ["2610.00002"], recorded = ["2610.00001"])
    close(kb)
    kb = open_kb(c)
    @test isempty(take(monday).read)
    @test K.reserve_watch_read!(kb, "daily"; day = monday + K.Day(1))
    @test !K.reserve_watch_read!(kb, "watch"; day = monday + K.Day(2))
    @test take(monday + K.Week(1)).read == ["2610.00001"]
    @test isempty(take(monday + K.Week(1)).read)
    @test only(K.mentions(kb, "2610.00001")).source == "watch"
    close(kb)
end

@zset "OpenAlex paper watch" begin
    kb = open_kb(temp_config(layers = Layer[], watch_citing_library = true))
    add_papers!(kb, ["2610.10001", "2610.10002"])
    K.execute!(kb, "UPDATE papers SET access = 'private' WHERE doc_id = '2610.10002'")
    calls = []
    work = Dict("id" => "https://openalex.org/W123", "doi" => "https://doi.org/10.1234/example",
                "title" => "Coral growth", "type" => "article", "publication_date" => "2026-10-01",
                "publication_year" => 2026, "abstract_inverted_index" => Dict("Corals" => [0]), "biblio" => nothing,
                "primary_location" => nothing, "authorships" => [], "locations" => [], "referenced_works" => ["https://openalex.org/W99"])
    function page(params; contact)
        q = Dict(params)
        push!(calls, q)
        startswith(q["filter"], "doi:") && return Dict("results" => [Dict("id" => "https://openalex.org/W99", "doi" => "10.48550/arxiv.2610.10001")])
        next = q["cursor"] == "*" ? "next" : nothing
        return Dict("meta" => Dict("next_cursor" => next), "results" => next === nothing ? [] : [work])
    end
    candidates = K.openalex_watch(kb, K.Date(2026, 9, 27); page)
    @test K.watch_library_dois(kb) == ["10.48550/arxiv.2610.10001"]
    @test length(candidates) == 1
    @test all(q -> !occursin("author.", q["filter"]), calls)
    @test any(q -> get(q, "cursor", "") == "next", calls)
    @test all(q -> !occursin("2610.10002", q["filter"]), calls)
    @test last(candidates).origins == ["Cites 10.48550/arxiv.2610.10001"]
    # An arXiv category and the OpenAlex citation filter all found the same paper.
    item = merge(first(candidates), (; doc_id = "2610.10003", origins = ["arXiv: example"]))
    place(c, items, progress) = [(; m, near = [], u = [1.0], area = missing, fit = missing, score = 0.5) for m in items]
    @test K.place_watch_candidates!(kb, [item; candidates]; place) == 1
    @test length(only(K.watched(kb)).origins) == 2
    @test K.place_watch_candidates!(kb, candidates; place = (args...) -> error("embedded twice")) == 0
    # A closed DOI stays a resource, even when the judge asked for a full read.
    K.execute!(kb, "DELETE FROM watch")
    @test K.place_watch_candidates!(kb, candidates; place) == 1
    K.execute!(kb, "UPDATE watch SET relevance = 3")
    old = K.DOI_RESOURCE[]
    oldsearch = K.ARXIV_TITLE_SEARCH[]
    try
        K.DOI_RESOURCE[] = (d; contact) -> K.Resource(; key = d, doi = d, title = "Coral growth")
        K.ARXIV_TITLE_SEARCH[] = (args...) -> K.PaperMeta[]
        result = K.take_watched!(kb; read_in_full = (args...) -> error("closed DOI charged"), record = ids -> nothing)
        @test isempty(result.read) && K.is_resource(only(result.recorded))
        @test isempty(K.query(kb, "SELECT key FROM kv WHERE key LIKE 'watch_reads/%'"))
        @test only(K.watch_taken(kb)).id == only(result.recorded)
        linked = K.watch_work(merge(work, Dict("id" => "https://openalex.org/W456", "doi" => nothing)), "Cites the library")
        @test K.place_watch_candidates!(kb, [linked]; place) == 1
        @test only(K.watch_json(kb))["work_id"] == "https://openalex.org/W456"
        K.execute!(kb, "UPDATE watch SET relevance = 3 WHERE doc_id = ?", (linked.doc_id,))
        @test K.take_watched!(kb; read_in_full = (args...) -> error("resource charged"), record = ids -> nothing).recorded == [linked.doc_id]
        @test K.resource_row(kb, linked.doc_id).url == "https://openalex.org/W456"
        @test isempty(K.query(kb, "SELECT key FROM kv WHERE key LIKE 'watch_reads/%'"))
        # A DOI that unexpectedly resolves to an existing private arXiv paper must not share it.
        oldcopies = K.DOI_COPIES[]
        try
            K.DOI_COPIES[] = (d; contact) -> (; arxiv = "2610.10002", pdfs = String[])
            private_doi = merge(first(candidates), (; doc_id = "10.1234/private", doi = "10.1234/private", work_id = nothing))
            @test K.place_watch_candidates!(kb, [private_doi]; place) == 1
            K.execute!(kb, "UPDATE watch SET relevance = 3 WHERE doc_id = '10.1234/private'")
            @test isempty(K.take_watched!(kb; read_in_full = (args...) -> error("private read")).read)
            @test K.scalar(kb, "SELECT access FROM papers WHERE doc_id = '2610.10002'") == "private"
            K.execute!(kb, """INSERT INTO watch (doc_id, title, authors, abstract, published, category, score, nearest,
                found_at, relevance, taken) VALUES ('2610.10002','Private','[]','','2001-01-01','',1,'[]',?,3,'deferred')""", (K.now_iso(),))
            @test isempty(K.take_watched!(kb; read_in_full = (args...) -> error("private queued paper")).read)
            @test all(p -> p.id != "2610.10002", K.daily_candidates(kb))
        finally
            K.DOI_COPIES[] = oldcopies
        end
    finally
        K.DOI_RESOURCE[] = old
        K.ARXIV_TITLE_SEARCH[] = oldsearch
        close(kb)
    end
end

@zset "missing references enter the paper watch" begin
    c = temp_config(layers = Layer[], watch_missing_per_check = 2, watch_min_internal_citations = 3,
                    watch_missing_weekly_reads = 1, watch_daily_reads = 4)
    kb = open_kb(c)
    refs = [K.CitedWork(; key = "first", arxiv = "0101.12345", text = "One", cited_by = ["a","b","c","d"]),
            K.CitedWork(; key = "second", arxiv = "0101.12346", text = "Two", cited_by = ["a","b","c"]),
            K.CitedWork(; key = "third", arxiv = "0101.12347", text = "Three", cited_by = ["a","b"])]
    ranked(kb; min_cited) = filter(r -> length(r.cited_by) >= min_cited, refs)
    arxiv(ids, c) = Dict(id => K.PaperMeta(; doc_id = id, version = "", title = id, abstract = "Old work",
                      authors = ["Rowan"], published = "2001-01-01", updated = "", primary_category = "", categories = String[]) for id in ids)
    found = K.missing_watch(kb; ranked, arxiv)
    @test getproperty.(found, :doc_id) == ["0101.12345", "0101.12346"]
    place(c, items, progress) = [(; m, near = [], u = [1.0], area = missing, fit = missing, score = 1.0) for m in items]
    @test K.place_watch_candidates!(kb, found; place) == 2
    @test isempty(K.missing_watch(kb; ranked, arxiv))
    @test all(p -> ismissing(p.relevance), K.watched(kb))
    K.execute!(kb, "UPDATE watch SET relevance = 3")
    day = K.Date(2026, 11, 23)
    take(at) = K.take_watched!(kb; today = () -> at, read_in_full = (ids, step) -> true, record = ids -> nothing)
    firstpass = take(day)
    @test length(firstpass.read) == length(firstpass.recorded) == 1
    @test isempty(take(day + K.Day(1)).read)
    @test K.reserve_watch_read!(kb, "watch"; day)
    @test isempty(K.daily_candidates(kb; automatic = true))
    @test take(day + K.Week(1)).read == firstpass.recorded
    # A later check must not forget its decisions merely because both references are old.
    @test K.watch!(kb; references = (kb; cancelled) -> [], now = K.DateTime(2026, 12, 1)) == 0
    @test length(K.watch_taken(kb)) == 2
    close(kb)
end
