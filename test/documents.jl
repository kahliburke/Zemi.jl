# Reading a paper: its ids, its kind, the layout of its pages, its passages, references, figures, authors and citation keys.
# Each testset is a statement of the file (see runtests.jl).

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

@zset "layout: headings numbered in sequence, and soft hyphens" begin
    sizes = [(500.0, 700.0) for _ in 1:3]
    serif(y, t) = span(60, y, t; size = 9.0, font = "NimbusRomNo9L-Regu")
    prose(page, y) = block(page, (line(serif(y + 12i, "Transects cross the reef flat from the crest to the lagoon at every site.")) for i in 0:5)...)
    head(page, y, t) = block(page, line(span(60, y, t; size = 9.0, font = "NimbusRomNo9L-Medi", bold = true)))
    outline(parts) = [s.title for s in parse_blocks([b for (page, y, t) in parts for b in (head(page, y, t), prose(page, y + 20))], sizes).sections]

    # A checklist after the references, numbered from 1 again, is not the paper's sections.
    @test outline([(1, 100, "1 Introduction"), (1, 200, "2 Methods"), (1, 300, "2.1 Sites"), (2, 100, "3 Results"),
                   (2, 200, "References"), (3, 100, "1. Claims"), (3, 200, "2. Limitations"), (3, 300, "3. Theory")]) ==
          ["1 Introduction", "2 Methods", "2.1 Sites", "3 Results", "References"]
    # Research questions numbered like sections: the sections are the run through the nearer headings.
    @test outline([(1, 100, "1 Introduction"), (1, 200, "1. Where do larvae settle?"), (1, 300, "2. When do they settle?"),
                   (2, 100, "2 Methods"), (2, 200, "3 Results"), (2, 300, "3.1 Settlement")]) ==
          ["1 Introduction", "2 Methods", "3 Results", "3.1 Settlement"]
    # A heading the parser missed (3.2) leaves the run unbroken, and a deeper one may open at 1.1.
    @test outline([(1, 100, "3 Results"), (1, 200, "3.1 Crest"), (1, 300, "3.3 Lagoon"), (2, 100, "4 Discussion"),
                   (2, 200, "4.1.1 Larvae")]) == ["3 Results", "3.1 Crest", "3.3 Lagoon", "4 Discussion", "4.1.1 Larvae"]
    # Letters start again under each section in some styles, and are left alone.
    @test outline([(1, 100, "I. INTRODUCTION"), (1, 200, "A. Sites"), (1, 300, "II. METHODS"), (2, 100, "A. Tiles")]) ==
          ["I. INTRODUCTION", "A. Sites", "II. METHODS", "A. Tiles"]

    # A soft hyphen at a line's end joins the word it breaks; anywhere else it is dropped.
    soft = parse_blocks([block(1, line(serif(100, "Larvae were counted at settle­")), line(serif(112, "ment on each re­ef tile.")))], sizes)
    @test only(x.text for x in soft.pieces if x.kind in (:paragraph, :front)) == "Larvae were counted at settlement on each reef tile."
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
    @test cites("T. Ames et al., Mar. Biol. 57, 066001 (2017), ISBN 9780444827623501300.") == ("2401.00005", :journal)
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
