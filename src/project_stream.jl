# The file inventory of a shared project, read directly from the source Zemi service.
# Only files explicitly kept on the project belong in this inventory. In particular,
# media_projects also records temporary permission to read an upload staged in an editor.
migration!(41, ["""CREATE TABLE project_stream_grants (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
    issued_by INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    token_hash TEXT NOT NULL UNIQUE,
    created_at TEXT NOT NULL,
    expires_at TEXT NOT NULL)"""])

const PROJECT_STREAM_HASH = r"\A[0-9a-f]{64}\z"

function stream_manager(kb, caller, key)
    return caller.via == :session && caller.admin === nothing &&
           project_access(kb, caller, key) >= MAINTAIN && manages_members(kb, caller, key)
end

function stream_grant_project(c)
    stream_manager(c.kb, c.caller, c[:key]) || not_permitted("Sign in as the project owner or an administrator")
    return project_id(c.kb, c[:key])
end

function stream_private(r)
    HTTP.setheader(r, "Cache-Control" => "private, no-store")
    return r
end

route!("POST", "/api/projects/:key/stream-grants"; need = "tasks.edit", project = MAINTAIN) do c
    contents = get(json_body(c), "contents", "files")
    contents in ("files", "project") || throw(ArgumentError("Unknown stream contents"))
    token = "zps_" * new_secret()
    expires = iso_in(Day(90))
    id = transaction(c.kb) do
        pid = stream_grant_project(c)
        insert_row!(c.kb, """INSERT INTO project_stream_grants
            (project_id, issued_by, token_hash, created_at, expires_at, contents) VALUES (?, ?, ?, ?, ?, ?)""",
            (pid, c.caller.user_id, secret_hash(token), now_iso(), expires, contents))
    end
    stream_private(json_response((; id, token, contents, expires_at = expires, scope = "project:$(uppercase(c[:key])):read")))
end

route!("GET", "/api/projects/:key/stream-grants"; need = "tasks.edit", project = MAINTAIN) do c
    pid = stream_grant_project(c)
    stream_private(json_response(query(c.kb, """SELECT id, created_at, expires_at, contents FROM project_stream_grants
        WHERE project_id = ? ORDER BY id""", (pid,))))
end

route!("POST", "/api/projects/:key/stream-grants/:id/revoke"; need = "tasks.edit", project = MAINTAIN) do c
    pid = stream_grant_project(c)
    changed!(c.kb, "DELETE FROM project_stream_grants WHERE id = ? AND project_id = ?", (c[:id], pid)) == 1 ||
        not_found("No such project stream grant")
    (; revoked = true)
end

"File names are project-local. Distinct names on a project can refer to the same bytes."
stream_file_rows(kb, pid) = query(kb, """SELECT f.name, f.hash, m.size FROM project_files f
    JOIN media m ON m.hash = f.hash WHERE f.project_id = ? ORDER BY f.name, f.hash""", (pid,))

function stream_grant(kb, req, key)
    auth = HTTP.header(req, "Authorization", "")
    startswith(auth, "Bearer zps_") || return nothing
    rows = query(kb, """SELECT g.project_id, g.issued_by, g.contents FROM project_stream_grants g
        JOIN projects p ON p.id = g.project_id WHERE p.key = ? AND g.token_hash = ? AND g.expires_at > ?""",
        (key, secret_hash(auth[8:end]), now_iso()))
    isempty(rows) && return nothing
    grant = only(rows)
    issuer = account_caller(kb, grant.issued_by, :session)
    return stream_manager(kb, issuer, key) ? grant : nothing
end

function project_stream_response(kb, req, parts)
    req.method == "GET" || return HTTP.Response(405, ["Allow" => "GET"])
    length(parts) >= 5 || return HTTP.Response(404)
    key = parts[4]
    # Resolve the grant and the object together. SQLite may reuse a deleted project's id.
    object = transaction(kb) do
        grant = stream_grant(kb, req, key)
        grant === nothing && return HTTP.Response(401, ["WWW-Authenticate" => "Bearer"])
        pid = grant.project_id
        if length(parts) == 5 && parts[5] == "manifest"
            grant.contents == "project" || return HTTP.Response(403)
            return fork_manifest(kb, key, grant.issued_by)
        end
        if length(parts) == 5 && parts[5] == "files"
            return json_response((; format = 1, kind = "project-files", project = key, files = stream_file_rows(kb, pid)))
        end
        length(parts) == 6 && parts[5] == "objects" || return HTTP.Response(404)
        hash = parts[6]
        occursin(PROJECT_STREAM_HASH, hash) || return HTTP.Response(404)
        grant.contents == "project" && return fork_object(kb, key, hash, grant.issued_by)
        size = scalar(kb, """SELECT m.size FROM project_files f JOIN media m ON m.hash = f.hash
            WHERE f.project_id = ? AND f.hash = ? LIMIT 1""", (pid, hash))
        return ismissing(size) ? HTTP.Response(404) : (; hash, size)
    end
    object isa HTTP.Response && return object
    (; hash, size) = object
    path = media_path(kb.config, hash)
    isfile(path) || restore_media!(kb, hash)
    isfile(path) || return HTTP.Response(404)
    bytes = read(path)
    length(bytes) == size && bytes2hex(sha256(bytes)) == hash || return HTTP.Response(500)
    return HTTP.Response(200, ["Content-Type" => "application/octet-stream", "X-Content-Type-Options" => "nosniff"], bytes)
end

"A read-only store on one Zemi origin. Its bearer credential is valid only at the source."
struct ProjectFileStore <: DatasetStore
    origin::String
    project::String
    token::String
    function ProjectFileStore(origin::AbstractString, project::AbstractString, token::AbstractString)
        uri = HTTP.URI(origin)
        uri.scheme == "https" && !isempty(uri.host) && isempty(uri.userinfo) &&
            uri.path in ("", "/") && isempty(uri.fragment) && isempty(uri.query) ||
            throw(ArgumentError("Supply the HTTPS origin of the source Zemi service"))
        key = uppercase(strip(project))
        occursin(r"\A[A-Z][A-Z0-9]{0,9}\z", key) || throw(ArgumentError("Invalid project key"))
        new(rstrip(origin, '/'), key, token)
    end
end
Base.show(io::IO, s::ProjectFileStore) = print(io, "ProjectFileStore(", repr(s.origin), ", ", repr(s.project), ")")

function read_object(s::ProjectFileStore, key::AbstractString; client = nothing, max_bytes::Int = 64 * 1024^2)
    hash = startswith(key, "objects/") ? chop(key; head = 8, tail = 0) : ""
    key in ("files", "manifest") || occursin(PROJECT_STREAM_HASH, hash) || throw(ArgumentError("Invalid project stream object"))
    0 <= max_bytes < typemax(Int) || throw(ArgumentError("Invalid byte limit"))
    buf = IOBuffer(; maxsize = max_bytes + 1)
    url = "$(s.origin)/federation/v1/projects/$(s.project)/$key"
    r = try
        HTTP.get(url, ["Authorization" => "Bearer $(s.token)"]; client, response_stream = buf,
                 cookies = false, redirect = false, status_exception = false, retry = false,
                 connect_timeout = 10, read_idle_timeout = 30, request_timeout = 120, decompress = false)
    catch e
        e isa InterruptException && rethrow()
        upstream_failed("Could not read the project stream over HTTPS")
    end
    r.status == 404 && return nothing
    r.status == 200 || error("Project stream returned HTTP $(r.status)")
    bytes = take!(buf)
    length(bytes) <= max_bytes || error("Project stream object exceeds the byte limit")
    isempty(hash) || bytes2hex(sha256(bytes)) == hash || error("Project stream object differs from its SHA-256")
    return bytes
end

function stream_files(s::ProjectFileStore; client = nothing)
    raw = read_object(s, "files"; client, max_bytes = 16 * 1024^2)
    raw === nothing && error("Project file inventory is missing")
    m = JSON.parse(String(raw))
    m["format"] === 1 && m["kind"] == "project-files" && m["project"] == s.project ||
        error("Unsupported project file inventory")
    return map(m["files"]) do f
        name, hash, size = f["name"], f["hash"], f["size"]
        name isa String && media_name(name) == name && hash isa String && occursin(PROJECT_STREAM_HASH, hash) &&
            size isa Int && size > 0 || error("Invalid project file entry")
        (; name, hash, size)
    end
end

function stream_file_bytes(s::ProjectFileStore, f; client = nothing, max_bytes::Int = 64 * 1024^2)
    f.size <= max_bytes || error("Project file exceeds the byte limit")
    bytes = read_object(s, "objects/$(f.hash)"; client, max_bytes = f.size)
    bytes !== nothing && length(bytes) == f.size || error("Missing or incomplete project file")
    return bytes
end

"Compare the project's explicitly kept names and bytes with their source, without writing either side."
function verify_project_files(kb::KB, s::ProjectFileStore; client = nothing)
    source = stream_files(s; client)
    local_files = stream_file_rows(kb, project_id(kb, s.project))
    names(files) = Set((f.name, f.hash) for f in files)
    matches = names(source) == names(local_files)
    for f in unique(f -> f.hash, source)
        bytes = stream_file_bytes(s, f; client, max_bytes = kb.config.media_max_mb * 1024^2)
        path = media_path(kb.config, f.hash)
        matches &= isfile(path) && read(path) == bytes
    end
    return (; matches, source_files = length(source), local_files = length(local_files))
end
