# The vectors' backups. A snapshot (see backup.jl) leaves out the vectors search uses: they live in
# Qdrant, outside the data folder, and are large. Instead, once a day (`[backup] vectors_every_hours`),
# each of the knowledge base's collections is snapshotted by Qdrant itself and the snapshot kept in
# `vectors/<time>/` beside the backups, compressed, with what it holds (`vectors.toml`: each layer's
# collection, points and the file's SHA-256). Only the latest `[backup] vectors_keep` are kept, and one is skipped,
# rather than filling the disk, when it would leave less than `[backup] min_free_gb` free. They stay on
# this machine: a copy off it holds none, and after losing the machine the vectors are made again from
# the database's texts (see `reembed!`).

"Where the vectors' snapshots are kept, beside the backups."
vectors_dir(c::Config) = joinpath(backup_dir(c), "vectors")

"How the last vectors' snapshot went, for the Status page."
const VECTORS_STATE = Ref((; ok_at = "", seconds = 0.0, error = "", error_at = "", skipped = ""))

"""
    vector_snapshots(config) -> Vector{NamedTuple}

The vectors' snapshots kept here, the latest first: `(; stamp, at, dir, layers, bytes)`, `layers`
each layer's `collection`, `points`, `file`, `sha256` and `bytes`.
"""
function vector_snapshots(c::Config)
    root = vectors_dir(c)
    isdir(root) || return NamedTuple[]
    out = NamedTuple[]
    for s in readdir(root)
        at = parse_backup_stamp(s)
        f = joinpath(root, s, "vectors.toml")
        (at === nothing || !isfile(f)) && continue
        layers = TOML.parsefile(f)["layers"]
        push!(out, (; stamp = s, at, dir = joinpath(root, s), layers, bytes = sum(l -> Int(l["bytes"]), values(layers); init = 0)))
    end
    return sort!(out; by = x -> x.at, rev = true)
end

"Whether a vectors' snapshot is due: `vectors_keep` is not 0 and the latest is `vectors_every_hours` old."
function vectors_due(c::Config; at::DateTime = now(UTC))
    c.backup.vectors_keep > 0 || return false
    s = VECTORS_STATE[]
    !isempty(s.error_at) && at - DateTime(s.error_at) < Minute(30) && return false
    latest = vector_snapshots(c)
    return isempty(latest) || (at - first(latest).at) / Hour(1) >= c.backup.vectors_every_hours - 1 / 60
end

"""
    snapshot_vectors!(config; at = now(UTC)) -> Union{String,Nothing}

Snapshot each of the knowledge base's collections (one per layer, those Qdrant has) into
`vectors/<time>/`, checking each file's size against what Qdrant wrote and keeping its SHA-256, then
keep only the latest `vectors_keep`. Skipped, returning `nothing`, when the disk would be left with
less than `min_free_gb` free: room for the last snapshot's size is asked for. Returns the folder.
"""
function snapshot_vectors!(c::Config; at::DateTime = now(UTC))
    root = vectors_dir(c)
    mkpath(root)
    last = vector_snapshots(c)
    need = c.backup.min_free_gb * 1e9 + (isempty(last) ? 0 : first(last).bytes)
    free = Base.Filesystem.diskstat(root).available
    if free < need
        VECTORS_STATE[] = (; VECTORS_STATE[]..., skipped = "Only $(round(free / 1e9; digits = 1)) GB free where the backups go: " *
                                                          "the vectors' snapshot needs about $(round(need / 1e9; digits = 1))")
        @warn VECTORS_STATE[].skipped
        return nothing
    end
    stamp = backup_stamp(at)
    part = joinpath(root, stamp * ".part")
    rm(part; force = true, recursive = true)
    mkpath(part)
    layers = Dict{String,Any}()
    try
        for l in c.layers
            coll = collection_name(c, l)
            n = Qdrant.point_count(coll)
            n === nothing && continue
            name = Qdrant.create_snapshot(coll)
            raw = joinpath(part, coll * ".snapshot")
            try
                Qdrant.download_snapshot(coll, name, raw)
            finally
                Qdrant.delete_snapshot(coll, name)
            end
            # Compressed: Qdrant's files are mostly room set aside, and a few points' snapshot is as large as many's.
            file = raw * ".zst"
            open(file, "w") do io
                z = ZstdCompressorStream(io; level = 3)
                open(r -> write(z, r), raw)
                close(z)
            end
            rm(raw)
            layers[l.name] = Dict("collection" => coll, "points" => n, "file" => basename(file),
                                  "sha256" => bytes2hex(open(sha256, file)), "bytes" => filesize(file))
        end
        write(joinpath(part, "vectors.toml"), sprint(TOML.print, Dict("at" => iso(at), "layers" => layers)))
        dest = joinpath(root, stamp)
        rm(dest; force = true, recursive = true)
        mv(part, dest)
    catch
        rm(part; force = true, recursive = true)
        rethrow()
    end
    for old in vector_snapshots(c)[c.backup.vectors_keep+1:end]
        rm(old.dir; recursive = true, force = true)
    end
    VECTORS_STATE[] = (; VECTORS_STATE[]..., skipped = "")
    return joinpath(root, stamp)
end

"""
    vectors!(config) -> Union{String,Nothing}

Take a vectors' snapshot (see [`snapshot_vectors!`](@ref)), noting how it went for the Status page.
"""
function vectors!(c::Config)
    started = time()
    try
        dir = snapshot_vectors!(c)
        dir === nothing && return nothing
        VECTORS_STATE[] = (; VECTORS_STATE[]..., ok_at = string(now(UTC)), seconds = round(time() - started; digits = 1),
                             error = "", error_at = "")
        @info "Snapshotted the vectors into $dir"
        return dir
    catch e
        VECTORS_STATE[] = (; VECTORS_STATE[]..., error = failure_message(e), error_at = string(now(UTC)))
        rethrow()
    end
end

"""
    restore_vectors!(config; stamp = the latest) -> Vector{NamedTuple}

Put the knowledge base's collections back from vectors' snapshot `stamp`: each file checked against
its SHA-256 first, then given to Qdrant, which replaces what the collection holds, and its points
counted against what the snapshot held. Returns `(; layer, collection, points)` for each.
"""
function restore_vectors!(c::Config; stamp::Union{AbstractString,Nothing} = nothing)
    snaps = vector_snapshots(c)
    isempty(snaps) && not_found("No vectors' snapshot here: make the vectors again with zemi reembed")
    i = stamp === nothing ? 1 : findfirst(x -> x.stamp == stamp, snaps)
    i === nothing && not_found("No vectors' snapshot $stamp: zemi backups --vectors lists them")
    s = snaps[i]
    out = NamedTuple[]
    for (layer, l) in sort!(collect(s.layers); by = first)
        file = joinpath(s.dir, l["file"])
        bytes2hex(open(sha256, file)) == l["sha256"] || error("$(l["file"]) is not the snapshot it was: its SHA-256 differs")
        raw = tempname(s.dir) * ".snapshot"
        try
            open(raw, "w") do out
                open(f -> write(out, ZstdDecompressorStream(f)), file)
            end
            Qdrant.upload_snapshot(l["collection"], raw)
        finally
            rm(raw; force = true)
        end
        n = Qdrant.point_count(l["collection"])
        n == l["points"] || error("$(l["collection"]) holds $(something(n, 0)) points after its restore, not the $(l["points"]) its snapshot held")
        push!(out, (; layer = String(layer), collection = String(l["collection"]), points = Int(n)))
    end
    return out
end

"""
    missing_vectors(kb) -> Vector{NamedTuple}

The layers whose vectors Qdrant lacks: its collection gone, or holding fewer points than the database
records as embedded (after a restore without the vectors, say). `(; layer, recorded, held)` each.
"""
function missing_vectors(kb::KB)
    out = NamedTuple[]
    for l in kb.config.layers
        recorded = Int(scalar(kb, "SELECT count(*) FROM embeddings WHERE layer = ?", (l.name,)))
        recorded == 0 && continue
        held = something(Qdrant.point_count(collection_name(kb.config, l)), 0)
        held < recorded && push!(out, (; layer = l.name, recorded, held))
    end
    return out
end

"""
    reembed!(kb; layers = the missing ones (see `missing_vectors`), progress = nothing) -> NamedTuple

Make the vectors of `layers` again from the database's texts: what the database records as embedded
in each is forgotten, and every document's units embedded anew, as reading it would, without reading
or summarizing anything again. `progress` is told how far it has got. Returns `(; layers, units,
seconds)`.
"""
function reembed!(kb::KB; layers = [m.layer for m in missing_vectors(kb)], progress = nothing)
    started = time()
    chosen = [l for l in kb.config.layers if l.name in layers]
    docs = [String(r.doc_id) for r in query(kb, "SELECT doc_id FROM papers ORDER BY id")]
    units, said = 0, Ref(0.0)
    for l in chosen
        execute!(kb, "DELETE FROM embeddings WHERE layer = ?", (l.name,))
        for (i, d) in enumerate(docs)
            units += embed_paper!(kb, l, d)
            if progress !== nothing && time() - said[] >= 1
                said[] = time()
                progress("Embedding $(l.name) again: $i of $(length(docs)) documents, $units units so far")
            end
        end
    end
    return (; layers = [l.name for l in chosen], units, seconds = round(time() - started; digits = 1))
end

"The vectors' snapshots, for the Status page."
function vectors_json(c::Config)
    snaps = vector_snapshots(c)
    s = VECTORS_STATE[]
    return Dict{String,Any}("keep" => c.backup.vectors_keep, "every_hours" => c.backup.vectors_every_hours,
                            "count" => length(snaps), "latest" => isempty(snaps) ? "" : first(snaps).stamp,
                            "bytes" => sum(x -> x.bytes, snaps; init = 0), "ok_at" => isempty(s.ok_at) ? "" : s.ok_at * "Z",
                            "error" => s.error, "error_at" => isempty(s.error_at) ? "" : s.error_at * "Z", "skipped" => s.skipped)
end
