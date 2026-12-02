# The knowledge base's schema: migrations applied to a knowledge base open in a running service, and
# how they are defined. Each testset is a statement of the file (see runtests.jl).

@zset "a knowledge base open in this process is brought up to the code's schema, kept first" begin
    # As when code is applied in a running service; a snapshot of the database is kept first.
    kb = open_kb(temp_config())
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
        close(kb)
    end
end

@zset "a migration defined again replaces it, and one defined early waits for those below it" begin
    # As Revise evaluates an edited one; nothing is migrated while one is missing. Each is defined in
    # one place: a second definition of a number would replace the first.
    kb = open_kb(temp_config())
    n = K.schema_version()
    kept = copy(K.MIGRATIONS[n])
    try
        @test K.migration!(n, ["SELECT 1"]) == n && K.schema_version() == n && K.MIGRATIONS[n] == ["SELECT 1"]
        K.migration!(n, kept)
        @test K.MIGRATIONS[n] == kept
        K.migration!(n + 2, ["SELECT 2"])
        @test K.schema_version() == n
        @test_throws "Migration $(n + 1) is missing" K.migrate!(kb)
        K.migration!(n + 1, ["SELECT 1"])
        @test K.schema_version() == n + 2 && K.MIGRATIONS[n + 2] == ["SELECT 2"]
    finally
        K.MIGRATIONS[n] = kept
        while length(K.MIGRATIONS) > n; pop!(K.MIGRATIONS); end
        close(kb)
    end
    @test K.schema_version() == n
    src = joinpath(pkgdir(K), "src")
    defined = [parse(Int, m[1]) for f in readdir(src; join = true) if endswith(f, ".jl")
               for m in eachmatch(r"^migration!\((\d+),"m, read(f, String))]
    @test allunique(defined) && sort(defined) == 1:n
end
