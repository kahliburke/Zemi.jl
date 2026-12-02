# The end-to-end test, with arXiv, Ollama and Qdrant for real: run only with ZEMI_INTEGRATION=1.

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
