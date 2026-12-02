# Searching: its defaults, embedding queries and batches, rank fusion, and measuring how well the layers find things.
# Each testset is a statement of the file (see runtests.jl).

@zset "search defaults" begin
    c = Config()
    @test c.search_layers == [l.name for l in c.layers if l.model == "qwen3-embedding:4b" && !l.trial] && c.search_keyword
    # A trial layer is neither built by a sync nor searched unless chosen.
    t = Config(; layers = [K.default_layers(); Layer(; name = "chunk-trial", model = "nomic-embed-text", unit = :chunk, trial = true)])
    @test all(l -> !l.trial, K.ingest_layers(t)) && !("chunk-trial" in t.search_layers)
    small = [Layer(; name = "a", model = "nomic-embed-text", unit = :chunk)]
    @test Config(; layers = small).search_layers == ["a"]             # no strongest model: every layer
end

@zset "search helpers" begin
    @test keyword_query("What is the reef crest?") == "\"what\" OR \"is\" OR \"the\" OR \"reef\" OR \"crest\""
    @test keyword_query("?!") == ""
    id = point_id("chunk-x", "c:2609.00001:3")
    @test id == point_id("chunk-x", "c:2609.00001:3") != point_id("chunk-y", "c:2609.00001:3")
    @test occursin(r"^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$", id)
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

@zset "embedding layers from the Configuration page" begin
    dir = mktempdir()
    cfg = joinpath(dir, "config.toml")
    write(cfg, """data_dir = "$(joinpath(dir, "data"))"\ncollection_prefix = "zemi_test"\nsummarizer = "deepseek-v4.1-flash"\n""")
    withenv("ZEMI_CONFIG" => cfg) do
        kb = open_kb(K.load_config())
        @test K.model_slug("qwen3-embedding:4b") == "qwen3-4b" && K.model_slug("nomic-embed-text") == "nomic"
        j = K.layers_json(kb)
        qwen = only(m for m in j["models"] if m["model"] == "qwen3-embedding:4b" && m["url"] == "")
        @test Set(l["kind"] for l in qwen["layers"]) == Set(["paper", "section", "chunk", "section-summary", "paper-summary"])
        @test any(l -> l["name"] == "section-summary-qwen3-4b" && l["source"] == "default", qwen["layers"])

        # Keep qwen's text layers and its paper summaries, drop the rest, and add a model for chunks.
        models = [Dict("model" => "qwen3-embedding:4b", "query_prefix" => K.qwen_query_prefix(),
                       "layers" => [Dict("kind" => "paper"), Dict("kind" => "section"), Dict("kind" => "paper-summary", "source" => "default")]),
                  Dict("model" => "all-minilm", "layers" => [Dict("kind" => "chunk", "trial" => true)])]
        K.save_layers!(kb, models)
        names = [l.name for l in kb.config.layers]
        @test names == ["paper-qwen3-4b", "section-qwen3-4b", "paper-summary-qwen3-4b", "chunk-all-minilm"]   # kept, kept, kept, new
        @test only(l for l in kb.config.layers if l.name == "chunk-all-minilm").trial
        @test only(l for l in kb.config.layers if l.name == "paper-summary-qwen3-4b").source == "deepseek-v4.1-flash"
        @test all(in(Set(names)), kb.config.search_layers)                      # no default search layer left behind
        @test [l.name for l in K.load_config().layers] == names                  # in the settings file
        @test_throws ErrorException K.save_layers!(kb, [])                       # at least one layer
        @test_throws ErrorException K.save_layers!(kb, [Dict("model" => "m", "layers" => [Dict("kind" => "everything")])])
        # A key read from this machine is the config file's to name: it is sent to the layer's address.
        for key in ("file:~/.ssh/id_ed25519", "env:CLAUDE_CODE_OAUTH_TOKEN", "opencode")
            @test_throws "Not permitted" K.save_layers!(kb, [Dict("model" => "m", "url" => "https://elsewhere.example", "key" => key,
                                                                  "layers" => [Dict("kind" => "chunk")])])
        end
        @test [l.name for l in kb.config.layers] == names                        # nothing changed by refused saves
        close(kb)
    end
end
