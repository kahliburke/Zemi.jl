# The explore page and the landscape of the knowledge base.
# Each testset is a statement of the file (see runtests.jl).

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
