# Backups: of the knowledge base, of the vectors, and off this machine.
# Each testset is a statement of the file (see runtests.jl).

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
