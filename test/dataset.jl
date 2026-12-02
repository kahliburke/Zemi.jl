# Datasets: exporting, streams, keys, S3, the site's parts, and the knowledge base as notebooks read it.
# Each testset is a statement of the file (see runtests.jl).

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

@zset "the knowledge base as a notebook reads it: what its reader sees, by project, each document as it now is" begin
    sh = shared_config(sign_up = :open, default_role = "Reader")
    slate = K.SlateConfig(; host = "{project}.slate.kb.example.org", projects = ["RF"], secret = "s3cret")
    kb = open_kb(temp_config(; shared = sh, layers = Layer[], slate))
    K.ensure_roles!(kb)
    account(email) = (uid = K.sign_in!(kb, sh, "Campus", email; email, verified = true); K.set_roles!(kb, uid, ["Learner"]); uid)
    as(uid) = K.session_caller(kb, K.start_session!(kb, uid, sh))
    ada, bea, cy = account("ada@x.org"), account("bea@x.org"), account("cy@x.org")
    K.create_project!(kb, "Reefs"; key = "RF", owner = ada, by = K.person("Ada"))
    K.create_project!(kb, "Other"; key = "OT", owner = cy, by = K.person("Cy"))
    K.set_member!(kb, "RF", bea, "viewer")
    paper(id, title; access = "open") =
        K.execute!(kb, "INSERT INTO papers (doc_id, title, published, added_at, access) VALUES (?, ?, '2026-09-01', ?, ?)", (id, title, K.now_iso(), access))
    paper("2609.00001", "Reef patches"); paper("2609.00002", "Tides")
    paper("rec-reef-notes", "Reef notes"; access = "projects"); K.link_document!(kb, "rec-reef-notes", "RF")
    paper("rec-other", "Other notes"; access = "projects"); K.link_document!(kb, "rec-other", "OT")
    paper("doc-mine", "Ada's draft"; access = "private"); K.hold_document!(kb, "doc-mine", ada)
    K.library_add!(kb, "RF", "2609.00001"; why = "The method.", by = K.person("Ada"))
    ids(m) = sort!([d["id"] for d in m["documents"]])
    manifest(c; kw...) = K.dataset_manifest(kb, c, K.DatasetAsk(; kw...))
    try
        # Everything the reader may see, each with the projects it belongs to among theirs.
        m = manifest(as(ada))
        @test ids(m) == ["2609.00001", "2609.00002", "doc-mine", "rec-reef-notes"] && m["full"]
        byid = Dict(d["id"] => d for d in m["documents"])
        @test byid["2609.00001"]["libraries"] == ["RF"] && byid["rec-reef-notes"]["projects"] == ["RF"]
        @test byid["rec-reef-notes"]["kind"] == "record" && byid["2609.00002"]["year"] == "2026" && length(byid["2609.00002"]["fingerprint"]) == 64
        @test ids(manifest(as(bea))) == ["2609.00001", "2609.00002", "rec-reef-notes"]
        @test ids(manifest(as(cy))) == ["2609.00001", "2609.00002", "rec-other"]
        @test isempty(manifest(as(cy))["documents"][1]["libraries"])            # RF is not Cy's to know of
        # Asked for less: a project's, a kind, some ids.
        @test ids(manifest(as(bea); project = "RF")) == ["2609.00001", "rec-reef-notes"]
        @test ids(manifest(as(ada); kinds = ["record"])) == ["rec-reef-notes"]
        @test ids(manifest(as(ada); ids = Set(["2609.00002", "rec-other"]))) == ["2609.00002"]
        @test_throws K.Refusal manifest(as(cy); project = "RF")
        # Given the version it has, a reader is told only what changed since.
        same = K.dataset_manifest(kb, as(bea), K.DatasetAsk(); since = manifest(as(bea))["version"])
        @test !same["full"] && isempty(same["documents"]) && isempty(same["removed"])
        v = same["version"]
        K.unlink_document!(kb, "rec-reef-notes", "RF")
        K.library_add!(kb, "RF", "2609.00002"; by = K.person("Ada"))
        d = K.dataset_manifest(kb, as(bea), K.DatasetAsk(); since = v)
        @test d["version"] != v && ids(d) == ["2609.00002"] && d["removed"] == ["rec-reef-notes"]
        @test K.dataset_manifest(kb, as(ada), K.DatasetAsk(); since = v)["full"]   # Bea's version is not Ada's
        K.link_document!(kb, "rec-reef-notes", "RF")
        # The long poll answers when the listing changes, and only then.
        v = manifest(as(bea); project = "RF")["version"]
        @test K.wait_dataset(kb, as(bea), K.DatasetAsk(; project = "RF"), v; timeout = 0.3)["version"] == v
        waiting = @async K.wait_dataset(kb, as(bea), K.DatasetAsk(; project = "RF"), v; timeout = 10)
        sleep(0.2)
        K.tasks_changed!()                                                     # a change that does not touch it
        sleep(0.2)
        @test !istaskdone(waiting)
        K.execute!(kb, "UPDATE papers SET title = 'Reef patches, revised' WHERE doc_id = '2609.00001'"); K.note_changes!(["2609.00001"])
        w = fetch(waiting)
        @test w["version"] != v && w["changed"] == ["2609.00001"] && !w["full"]

        # A document's data, exported once as it now is, and again once it changes.
        doc = K.dataset_document(kb, as(bea), "rec-reef-notes")
        json = K.gunzip(read(doc.json))
        @test K.bytes2hex(K.sha256(json)) == doc.sha && K.JSON.parse(String(json))["paper"]["title"] == "Reef notes" && doc.vectors === nothing
        @test K.dataset_document(kb, as(bea), "rec-reef-notes").json == doc.json
        K.execute!(kb, "UPDATE papers SET title = 'Reef notes, kept' WHERE doc_id = 'rec-reef-notes'")
        again = K.dataset_document(kb, as(bea), "rec-reef-notes")
        @test again.fingerprint != doc.fingerprint && !isfile(doc.json) && isfile(again.json)
        @test_throws K.Refusal K.dataset_document(kb, as(cy), "rec-reef-notes")
        @test_throws K.Refusal K.dataset_document(kb, as(bea), "doc-mine")
        # Findings of the reader's projects; links only to what they see.
        K.execute!(kb, "INSERT INTO document_links (from_id, to_id, kind) VALUES (?, ?, 'refers'), (?, ?, 'refers')",
                   (K.paper_id(kb, "2609.00001"), K.paper_id(kb, "rec-other"), K.paper_id(kb, "2609.00001"), K.paper_id(kb, "2609.00002")))
        @test [l["to"] for l in K.dataset_links(kb, as(bea), K.DatasetAsk())] == ["2609.00002"]
        K.create_finding!(kb, "RF", "Reefs recover"; by = K.person("Ada"))
        @test [f["claim"] for f in K.dataset_findings(kb, as(bea))] == ["Reefs recover"] && isempty(K.dataset_findings(kb, as(cy)))

        # Over HTTP: a person with their session; the project's hosted hub with its secret, as its members.
        req(target; host = "kb.example.org", headers = Pair{String,String}[]) = K.HTTP.Request("GET", target, ["Host" => host, headers...])
        go(r) = K.respond_service(kb, r; shared = true)
        r = go(req("/api/dataset?project=RF"; headers = ["Cookie" => "kb_session=$(K.start_session!(kb, bea, sh))"]))
        @test r.status == 200 && ids(K.JSON.parse(String(r.body))) == ["2609.00001", "2609.00002", "rec-reef-notes"]
        @test go(req("/api/dataset")).status == 401
        host, secret = "rf.slate.kb.example.org", K.slate_hub_secret(slate, "RF")
        hub(target; s = secret) = go(req(target; host, headers = ["X-Zemi-Hub-Secret" => s]))
        @test hub("/.zemi/dataset"; s = "nope").status == 403
        h = K.JSON.parse(String(hub("/.zemi/dataset").body))
        @test ids(h) == ["2609.00001", "2609.00002", "rec-reef-notes"] && only(d for d in h["documents"] if d["id"] == "rec-reef-notes")["projects"] == ["RF"]
        g = hub("/.zemi/dataset/doc/rec-reef-notes")
        @test g.status == 200 && K.HTTP.header(g, "X-Zemi-Sha256") == again.sha
        @test hub("/.zemi/dataset/doc/rec-other").status == 404 && hub("/.zemi/dataset/doc/doc-mine").status == 404
        @test [f["claim"] for f in K.JSON.parse(String(hub("/.zemi/dataset/findings").body))["findings"]] == ["Reefs recover"]
    finally
        close(kb)
    end
end
