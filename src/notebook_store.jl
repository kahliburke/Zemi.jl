# A hosted project's notebooks, kept by the knowledge base (ZEMI-344). The project's hub edits them in
# its box (hosted_containers.jl), the working copy. The knowledge base copies what changed into its
# content, `projects/<KEY>/notebooks/`, and keeps every version it copies as a revision: when, and who
# was in the notebook's room since the one before. It alone writes the content and the revisions; the
# container reaches nothing but its box.
#
# A changed file is taken once it has been still for `REVISION_SETTLE` seconds, or after
# `REVISION_EVERY` of continuous change, and when its hub stops. Only regular files of at most
# `REVISION_MAX_BYTES`, owned by the container's user and read through a handle that followed no link,
# are taken: a cell could otherwise point the knowledge base at its own files. Hidden files,
# environments' manifests and the joined copies (`rooms/`) stay out.
#
# Projects are members-only, which the dataset's streams cannot honour, so `projects/` is not carried
# by content sync (see `content_files`), and the site's build reads none of it.

migration!(37, ["""CREATE TABLE notebook_revisions (
        id INTEGER PRIMARY KEY,
        project TEXT NOT NULL,
        path TEXT NOT NULL,
        hash TEXT NOT NULL,
        document TEXT NOT NULL DEFAULT '',
        at TEXT NOT NULL,
        people TEXT NOT NULL DEFAULT '[]',
        restored INTEGER REFERENCES notebook_revisions(id) ON DELETE SET NULL)""",
    "CREATE INDEX notebook_revisions_file ON notebook_revisions (project, path, id)"])

const REVISION_SETTLE = 120.0
const REVISION_EVERY = 900.0
const REVISION_MAX_BYTES = 20 * 1024^2

"The content's folder of the projects' own files, which content sync leaves out."
const PROJECTS_CONTENT = "projects"

"Project `key`'s notebooks in the content: `projects/<KEY>/notebooks/`."
project_notebooks_dir(c::Config, key::AbstractString) = content_path(c, PROJECTS_CONTENT, uppercase(String(key)), "notebooks")

"Where the revisions' data is kept, by hash, compressed: the data folder's `revisions/`."
revision_dir(c::Config) = joinpath(c.data_dir, "revisions")

"Project `p`'s notebooks folder in its box, the hub's working copy."
box_notebooks(hc::HubContainers, p::AbstractString) = joinpath(hub_box(hc, p), "notebooks", uppercase(String(p)))

_my_uid() = ccall(:getuid, UInt32, ())

"""
    read_kept(path; owner = nothing) -> Vector{UInt8} or nothing

The bytes of the regular file at `path`, read through a handle that followed no link, and only if the
file is owned by `owner` (a uid) when one is given; `nothing` otherwise, or when it is larger than
`REVISION_MAX_BYTES`.
"""
function read_kept(path::AbstractString; owner = nothing)
    f = try
        Base.Filesystem.open(path, Base.Filesystem.JL_O_RDONLY | Base.Filesystem.JL_O_NOFOLLOW)
    catch
        return nothing
    end
    try
        st = stat(f)
        (isfile(st) && st.size <= REVISION_MAX_BYTES && (owner === nothing || st.uid == owner)) || return nothing
        return read(f)
    catch
        return nothing
    finally
        close(f)
    end
end

"""
    kept_files(dir; owner = nothing) -> Dict{String,Vector{UInt8}}

The files under `dir` that are kept (see the top of this file), as their path in it (with `/`) =>
their bytes. Linked folders are not entered, and `rooms/` at the top is left out.
"""
function kept_files(dir::AbstractString; owner = nothing)
    out = Dict{String,Vector{UInt8}}()
    isdir(dir) || return out
    walk(d, rel) = for e in (try readdir(d) catch; String[] end)
        (startswith(e, ".") || occursin('\\', e) || (isempty(rel) && e == "rooms")) && continue
        p, r = joinpath(d, e), isempty(rel) ? e : rel * "/" * e
        st = try lstat(p) catch; continue end
        if isdir(st)
            walk(p, r)
        elseif isfile(st) && !env_manifest(e)
            b = read_kept(p; owner)
            b === nothing || (out[r] = b)
        end
    end
    walk(dir, "")
    return out
end

"Write `bytes` to `file` whole: to a part beside it, then moved into place."
function write_whole(file::AbstractString, bytes)
    mkpath(dirname(file))
    write(file * ".part", bytes)
    mv(file * ".part", file; force = true)
    return file
end

"The notebook's document id (Slate's `docid`, its room's) from a notebook file's text; `\"\"` without one."
function notebook_document(path::AbstractString, bytes)
    endswith(path, ".jl") || return ""
    m = match(r"^#\s+docid\s*=\s*([A-Za-z0-9._:-]{1,128})\s*$"m, String(copy(bytes)))
    return m === nothing ? "" : String(m[1])
end

# ── Who worked on a notebook ─────────────────────────────────────────────────────────────────────

const REV_PENDING = Dict{Tuple{String,String},NamedTuple}()    # (project, path) → (; hash, first, last): a change not yet taken
const REV_SEEN = Dict{Tuple{String,String},Dict{Int,Float64}}()  # (project, document) → account id → when last seen in its room
const REV_LOCK = ReentrantLock()

"Note who is in each project's rooms now, for the revisions taken later (see [`revision_people`](@ref))."
function note_presence!(; now::Real = time(), presence = room_presence())
    lock(REV_LOCK) do
        for (room, ps) in presence
            parts = split(room, '/'; limit = 2)
            length(parts) == 2 || continue
            seen = get!(Dict{Int,Float64}, REV_SEEN, (String(parts[1]), String(parts[2])))
            for p in ps
                (p.server || p.user_id === nothing) || (seen[p.user_id] = now)
            end
        end
        for (k, seen) in REV_SEEN
            filter!(((_, t),) -> now - t < 2 * 86400, seen)
        end
        filter!(((_, seen),) -> !isempty(seen), REV_SEEN)
    end
    return nothing
end

"""
    revision_people(kb, project, document, since; now) -> Vector{Int}

The accounts in `document`'s room of `project` (any of its rooms for `document` `\"\"`, a file that is no
notebook) from `since` (an ISO time, `missing` for always) to now: those seen there, and those who joined it.
"""
function revision_people(kb::KB, project::AbstractString, document::AbstractString, since)
    t0 = since === missing || since === nothing ? 0.0 : datetime2unix(parse_iso(since))
    ids = Set{Int}()
    lock(REV_LOCK) do
        for ((p, d), seen) in REV_SEEN
            p == project && (isempty(document) || d == document) || continue
            for (uid, t) in seen
                t >= t0 && push!(ids, uid)
            end
        end
    end
    rooms = isempty(document) ? query(kb, "SELECT user_id FROM room_contributors WHERE room LIKE ? AND last_at >= ?", (project * "/%", iso(t0))) :
                                query(kb, "SELECT user_id FROM room_contributors WHERE room = ? AND last_at >= ?", (collab_room(project, document), iso(t0)))
    foreach(r -> push!(ids, Int(r.user_id)), rooms)
    return sort!(collect(ids))
end

# ── Revisions ────────────────────────────────────────────────────────────────────────────────────

"""
    record_revision!(kb, project, path, bytes; now = time(), restored = nothing, people = nothing) -> Int

Put `bytes` (`nothing`: the file is gone) in the content as `project`'s notebook file `path`, and record
the revision; returns its id. `people` default to those in its room since the file's revision before.
"""
function record_revision!(kb::KB, project::AbstractString, path::AbstractString, bytes; now::Real = time(),
                          restored = nothing, people = nothing)
    c, p = kb.config, uppercase(String(project))
    safe_content_path(path) || error("Not a path in a project's notebooks: $path")
    before = query(kb, "SELECT at, document FROM notebook_revisions WHERE project = ? AND path = ? ORDER BY id DESC LIMIT 1", (p, path))
    file = joinpath(project_notebooks_dir(c, p), split(path, '/')...)
    hash = ""
    if bytes === nothing
        rm(file; force = true)
    else
        hash = bytes2hex(sha256(bytes))
        obj = joinpath(revision_dir(c), hash)
        isfile(obj) || write_whole(obj, gzip(bytes))
        write_whole(file, bytes)
    end
    doc = bytes === nothing ? (isempty(before) ? "" : String(only(before).document)) : notebook_document(path, bytes)
    who = people === nothing ? revision_people(kb, p, doc, isempty(before) ? missing : only(before).at) : people
    return Int(scalar(kb, "INSERT INTO notebook_revisions (project, path, hash, document, at, people, restored) VALUES (?, ?, ?, ?, ?, ?, ?) RETURNING id",
                      (p, path, hash, doc, iso(now), JSON.json(who), something(restored, missing))))
end

"""
    take_revisions!(kb, project; now = time(), final = false) -> Vector{String}

Copy into the content the files of `project`'s folder in its box that differ from it, each once it has
settled (see the top of this file), or at once with `final`, recording a revision of each. A box with
nothing in it removes nothing: it is more likely new, or broken, than emptied. Returns the paths taken.
"""
function take_revisions!(kb::KB, project::AbstractString; now::Real = time(), final::Bool = false)
    s = hosted_slate(kb)
    (s === nothing || s.containers === nothing) && return String[]
    p, hc = uppercase(String(project)), s.containers
    dir = box_notebooks(hc, p)
    isdir(dir) || return String[]
    # Only files written as the container's user: whoever owns the box's folder, which under rootless
    # Docker is another uid here than `hc.uid`.
    o = stat(dir).uid
    box = kept_files(dir; owner = o == _my_uid() ? nothing : o)
    here = Dict(r => bytes2hex(sha256(b)) for (r, b) in kept_files(project_notebooks_dir(kb.config, p)))
    taken = String[]
    for path in sort!(collect(union(keys(box), keys(here))))
        bytes = get(box, path, nothing)
        h = bytes === nothing ? "" : bytes2hex(sha256(bytes))
        key = (p, path)
        if h == get(here, path, "") || (bytes === nothing && isempty(box))
            lock(() -> delete!(REV_PENDING, key), REV_LOCK)
            continue
        end
        due = lock(REV_LOCK) do
            q = get(REV_PENDING, key, nothing)
            q = q === nothing ? (; hash = h, first = now, last = now) : q.hash == h ? q : (; hash = h, first = q.first, last = now)
            REV_PENDING[key] = q
            final || now - q.last >= REVISION_SETTLE || now - q.first >= REVISION_EVERY
        end
        due || continue
        record_revision!(kb, p, path, bytes; now)
        lock(() -> delete!(REV_PENDING, key), REV_LOCK)
        push!(taken, path)
    end
    return taken
end

"Take the hosted projects' revisions (see [`take_revisions!`](@ref)), noting first who is in their rooms."
function take_all_revisions!(kb::KB; now::Real = time())
    s = hosted_slate(kb)
    (s === nothing || s.containers === nothing) && return nothing
    note_presence!(; now)
    for p in s.projects
        try
            take_revisions!(kb, p; now)
        catch e
            @warn "Taking a hosted project's notebook revisions failed" project = p exception = e
        end
    end
    return nothing
end

"""
    fill_box!(c, project, dir)

Fill `project`'s new folder in its box (`dir`, still the knowledge base's) from the content, so a box
made again starts from the notebooks the knowledge base keeps.
"""
function fill_box!(c::Config, project::AbstractString, dir::AbstractString)
    for (path, bytes) in kept_files(project_notebooks_dir(c, project))
        write_whole(joinpath(dir, split(path, '/')...), bytes)
    end
    return dir
end

"""
    write_to_box!(hc, project, path, bytes)

Write `bytes` to `path` in `project`'s folder in its box: directly when the folder is the knowledge
base's, else as the container's user, in a container of its own with no network, from a folder of the
knowledge base's in the box beside it.
"""
function write_to_box!(hc::HubContainers, project::AbstractString, path::AbstractString, bytes)
    safe_content_path(path) || error("Not a path in a project's notebooks: $path")
    dir = box_notebooks(hc, project)
    if !isdir(dir) || stat(dir).uid == _my_uid()
        write_whole(joinpath(dir, split(path, '/')...), bytes)
        return nothing
    end
    incoming = mktempdir(hub_box(hc, project); prefix = ".incoming-")
    try
        write(joinpath(incoming, "file"), bytes)
        chmod(incoming, 0o755)
        chmod(joinpath(incoming, "file"), 0o644)
        r = docker("run", "--rm", "--user", "$(hc.uid):$(hc.uid)", "--network", "none", "--cap-drop", "ALL",
                   "-v", "$incoming:/in:ro", "-v", "$dir:/nb", hub_image!(hc),
                   "sh", "-c", "mkdir -p \"\$(dirname \"/nb/\$1\")\" && cp /in/file \"/nb/\$1.part\" && mv \"/nb/\$1.part\" \"/nb/\$1\"", "sh", path)
        r.ok || error("Could not write into the project's box: " * first(r.err, 300))
    finally
        rm(incoming; recursive = true, force = true)
    end
    return nothing
end

"A revision's data, from the revisions' store, checked against its hash."
function revision_bytes(c::Config, hash::AbstractString)
    occursin(r"^[0-9a-f]{64}$", hash) || error("Not a revision's hash")
    obj = joinpath(revision_dir(c), hash)
    isfile(obj) || not_found("The revision's data is missing")
    bytes = gunzip(read(obj))
    bytes2hex(sha256(bytes)) == hash || error("The revision's data does not match its hash")
    return bytes
end

function _revision_row(kb::KB, project::AbstractString, id::Integer)
    r = query(kb, "SELECT * FROM notebook_revisions WHERE id = ? AND project = ?", (id, uppercase(String(project))))
    isempty(r) && not_found("No such revision of $(project)'s notebooks")
    return only(r)
end

_account_names(kb::KB, ids) = isempty(ids) ? String[] :
    [String(r.name) for r in query(kb, "SELECT COALESCE(NULLIF(name, ''), email) AS name FROM users WHERE id IN ($(join(fill("?", length(ids)), ","))) ORDER BY name",
                                   Tuple(ids))]

"""
    notebook_history(kb, project, path) -> Vector{NamedTuple}

The revisions of `project`'s notebook file `path`, the latest first: `(; id, at, hash, people, restored,
removed)`, `people` by name, `restored` the revision it put back (0 for none), `removed` whether the file
was taken away.
"""
notebook_history(kb::KB, project::AbstractString, path::AbstractString) =
    [(; id = Int(r.id), at = String(r.at), hash = String(r.hash), people = _account_names(kb, Int.(JSON.parse(r.people))),
        restored = r.restored === missing || r.restored === nothing ? 0 : Int(r.restored), removed = isempty(r.hash))
     for r in query(kb, "SELECT * FROM notebook_revisions WHERE project = ? AND path = ? ORDER BY id DESC", (uppercase(String(project)), path))]

"""
    removed_notebooks(kb, project) -> Vector{NamedTuple}

`project`'s notebook files whose latest revision took them away: `(; path, at)`, for restoring one.
"""
removed_notebooks(kb::KB, project::AbstractString) =
    [(; path = String(r.path), at = String(r.at)) for r in query(kb, """
        SELECT path, at FROM notebook_revisions r WHERE project = ? AND hash = '' AND
          id = (SELECT max(id) FROM notebook_revisions WHERE project = r.project AND path = r.path) ORDER BY at DESC""", (uppercase(String(project)),))]

"""
    revision_diff(kb, project, id; against = 0) -> String

The change revision `id` of `project`'s notebooks made, as a unified diff: from revision `against` of
the same file, else from the revision before it (nothing, for the first).
"""
function revision_diff(kb::KB, project::AbstractString, id::Integer; against::Integer = 0)
    r = _revision_row(kb, project, id)
    a = against > 0 ? _revision_row(kb, project, against) :
        (x = query(kb, "SELECT * FROM notebook_revisions WHERE project = ? AND path = ? AND id < ? ORDER BY id DESC LIMIT 1",
                   (r.project, r.path, r.id)); isempty(x) ? nothing : only(x))
    a === nothing || a.path == r.path || error("The two revisions are of different files")
    text(x) = x === nothing || isempty(x.hash) ? UInt8[] : revision_bytes(kb.config, x.hash)
    label(x) = x === nothing ? "(none)" : "$(x.path) $(x.at)"
    mktempdir() do d
        fa, fb = joinpath(d, "a"), joinpath(d, "b")
        write(fa, text(a)); write(fb, text(r))
        out = IOBuffer()
        run(pipeline(ignorestatus(`diff -u -L $(label(a)) -L $(label(r)) $fa $fb`); stdout = out))
        return String(take!(out))
    end
end

"""
    restore_revision!(kb, caller, project, id) -> Int

Put revision `id` of `project`'s notebook file back: into the hub's box, where the hub takes it in as an
outside edit, and into the content, as a new revision by `caller`. Returns the new revision's id.
"""
function restore_revision!(kb::KB, caller::Caller, project::AbstractString, id::Integer)
    s = hosted_slate(kb)
    p = uppercase(String(project))
    (s === nothing || s.containers === nothing || !(p in s.projects)) && error("$(p)'s notebooks are not kept by this knowledge base")
    r = _revision_row(kb, p, id)
    isempty(r.hash) && error("That revision took the file away: restore one before it")
    bytes = revision_bytes(kb.config, r.hash)
    write_to_box!(s.containers, p, r.path, bytes)
    new = record_revision!(kb, p, r.path, bytes; restored = Int(r.id), people = caller.user_id === nothing ? Int[] : [caller.user_id])
    lock(() -> delete!(REV_PENDING, (p, String(r.path))), REV_LOCK)
    return new
end
