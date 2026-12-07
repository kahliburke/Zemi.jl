# A one-time project fork. All references on the wire use public keys, task and note numbers, or
# milestone names. Only the columns below can cross the boundary in format 1.
migration!(43,
           ["ALTER TABLE findings ADD COLUMN fork_recheck TEXT NOT NULL DEFAULT '[]'",
            "ALTER TABLE finding_evidence ADD COLUMN foreign_basis INTEGER NOT NULL DEFAULT 0",
            "ALTER TABLE project_stream_grants ADD COLUMN contents TEXT NOT NULL DEFAULT 'files'",
            """CREATE TABLE project_import_grants (
                id INTEGER PRIMARY KEY AUTOINCREMENT, origin TEXT NOT NULL, project TEXT NOT NULL,
                issued_by INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                token_hash TEXT NOT NULL UNIQUE, expires_at TEXT NOT NULL, read_papers INTEGER NOT NULL)""",
            """CREATE TABLE project_forks (project_id INTEGER PRIMARY KEY REFERENCES projects(id) ON DELETE CASCADE,
                origin TEXT NOT NULL, snapshot TEXT NOT NULL, captured_at TEXT NOT NULL, imported_at TEXT NOT NULL)""",
            """CREATE TABLE fork_media_credits (project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                hash TEXT NOT NULL REFERENCES media(hash) ON DELETE CASCADE, added_by TEXT NOT NULL, added_at TEXT NOT NULL,
                PRIMARY KEY(project_id,hash))""",
            """CREATE TABLE fork_codebases (project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
                document TEXT NOT NULL, position INTEGER NOT NULL, added_by TEXT NOT NULL, added_at TEXT NOT NULL,
                PRIMARY KEY(project_id, document))"""])

const FORK_COLUMNS = (projects="key name description next_number archived created_by created_at next_finding",
                      milestones="name description due closed created_at closed_at starts",
                      library="kind target why status added_by by_agent added_at",
                      tasks="number title body status blocked priority assignee position created_by by_agent created_at updated_at archived_at declined_at asap_at",
                      task_links="kind target label",
                      task_events="number at who by_agent by_person kind text detail resolved_at edited_at to_whom to_person",
                      task_note_edits="at who by_agent text",
                      findings="number claim body status created_by by_agent created_at updated_at published_at status_reason status_by archived_at archived_by recheck created_person status_person archived_person",
                      finding_versions="claim body status changed_by by_agent changed_at status_reason by_person",
                      finding_evidence="kind target relation excerpt page detail added_by added_at note basis by_person",
                      finding_comments="who by_agent text at edited_at earlier by_person",
                      fork_codebases="document position added_by added_at")
const FORK_DATA_LIMIT = 16 * 1024^2
const FORK_TOTAL_LIMIT = 512 * 1024^2
fork_hash(bytes) = bytes2hex(sha256(bytes))
fork_json(data) = JSON.json(data; sort_keys=true, omit_null=false)
fork_columns(table) = split(getproperty(FORK_COLUMNS, Symbol(table)))
fork_rows(kb, sql, pid) = rows_as_dicts(query(kb, sql, (pid,)))

function fork_records(kb, key; emails=kb.config.federation_author_emails)
    pid = project_id(kb, key)
    data = Dict{String,Any}()
    function collect_rows(table, joins, where, order; extra="")
        cols = join(("r." * c for c in fork_columns(table)), ", ")
        return data[table] = fork_rows(kb, "SELECT $cols $extra FROM $table r $joins WHERE $where = ? ORDER BY $order",
                                       pid)
    end
    collect_rows("projects", "LEFT JOIN milestones m ON m.id=r.active_milestone_id", "r.id", "r.id";
                 extra=", m.name AS active")
    collect_rows("milestones", "", "r.project_id", "r.name")
    collect_rows("library", "", "r.project_id", "r.kind, r.target")
    collect_rows("tasks", "LEFT JOIN tasks p ON p.id=r.parent_id LEFT JOIN milestones m ON m.id=r.milestone_id",
                 "r.project_id", "r.number"; extra=", p.number AS parent, m.name AS milestone")
    task = "JOIN tasks t ON t.id=r.task_id"
    collect_rows("task_links", task, "t.project_id", "t.number, r.kind, r.target"; extra=", t.number AS task")
    collect_rows("task_events", "$task LEFT JOIN task_events p ON p.id=r.reply_to", "t.project_id", "t.number, r.id";
                 extra=", t.number AS task, p.number AS reply")
    collect_rows("task_note_edits", "JOIN task_events e ON e.id=r.event_id JOIN tasks t ON t.id=e.task_id",
                 "t.project_id", "t.number, e.number, r.id"; extra=", t.number AS task, e.number AS event")
    collect_rows("findings", "", "r.project_id", "r.number")
    for table in ("finding_versions", "finding_evidence", "finding_comments")
        collect_rows(table, "JOIN findings f ON f.id=r.finding_id", "f.project_id", "f.number, r.id";
                     extra=", f.number AS finding")
    end
    data["fork_codebases"] = rows_as_dicts(query(kb, """SELECT d.doc_id AS document, c.position, c.added_by, c.added_at
        FROM project_codebases c JOIN papers d ON d.id=c.codebase_id WHERE c.project_id=?
        UNION ALL SELECT document, position, added_by, added_at FROM fork_codebases
        WHERE project_id=? ORDER BY position, document""", (pid, pid)))
    fork_identities!(kb, data; emails)
    return data
end

# Account identifiers are emails on a shared service. Names can be retained without identifying a
# local account. Only an exact, existing email may become a local association on import.
function fork_identities!(kb, data; emails)
    users = Dict(lowercase(r.email) => r.name for r in query(kb, "SELECT email, name FROM users"))
    function label(value)
        occursin('@', value) || return value
        name = get(users, lowercase(value), "")
        return isempty(name) || occursin('@', name) ? "External contributor" : name
    end
    account(value) = emails && haskey(users, lowercase(value)) ? lowercase(value) : ""
    person(value) = isempty(account(value)) ? label(value) : account(value)
    for (table, rows) in data, row in rows
        for field in ("by_person", "created_person", "status_person", "archived_person")
            haskey(row, field) && (row[field] = account(row[field]))
        end
        for field in ("who", "created_by", "status_by", "archived_by", "added_by", "changed_by")
            haskey(row, field) && (row[field] = replace(row[field], r"[^\s<>@]+@[^\s<>@]+" => label))
        end
        for field in ("assignee", "to_person")
            haskey(row, field) || continue
            value = row[field]
            display = field * "_name"
            email = account(value)
            name = isempty(email) ? label(get(row, display, value)) : label(email)
            row[display] = name
            row[field] = isempty(email) ? name : email
        end
        if table == "task_links" && row["kind"] == "person"
            row["target"] = person(row["target"])
        elseif table == "task_events" && row["kind"] == "edit"
            detail = JSON.parse(row["detail"])
            if get(detail, "field", "") == "assignee"
                for field in ("from", "to")
                    get(detail, field, nothing) isa String && (detail[field] = person(detail[field]))
                end
                row["detail"] = fork_json(detail)
            end
        end
    end
    sort!(data["task_links"]; by=r -> (r["task"], r["kind"], r["target"]))
    return data
end

function fork_media(kb, key, data)
    pid = project_id(kb, key)
    files = stream_file_rows(kb, pid)
    names = Set((String(f.hash), String(f.name)) for f in files)
    kept = copy(names)
    for rows in values(data), row in rows, value in values(row)
        value isa AbstractString || continue
        for m in eachmatch(MEDIA_ADDRESS, value)
            push!(names, (String(m[1]), String(m[2])))
        end
    end
    media = Dict(r.hash => r for r in query(kb, """SELECT m.hash,m.size,
        coalesce(c.added_by,m.added_by) AS added_by,coalesce(c.added_at,m.added_at) AS added_at
        FROM media_projects p JOIN media m ON m.hash=p.hash LEFT JOIN fork_media_credits c
        ON c.project_id=p.project_id AND c.hash=m.hash WHERE p.project_id=?""", (pid,)))
    return map(sort!(collect(names))) do (hash, name)
        haskey(media, hash) || error("A project attachment is unavailable to this project")
        m = media[hash]
        return Dict("hash"=>hash, "name"=>name, "size"=>m.size, "kept"=>(hash, name) in kept,
                    "added_by"=>replace(m.added_by, r"[^\s<>@]+@[^\s<>@]+" => "External contributor"),
                    "added_at"=>m.added_at)
    end
end

function fork_snapshot(kb, key; emails=kb.config.federation_author_emails)
    data = fork_records(kb, key; emails)
    return Dict("format"=>1, "kind"=>"project", "project"=>key, "records"=>data, "media"=>fork_media(kb, key, data))
end

function exportable_fork(kb, key, issuer)
    data = fork_snapshot(kb, key)
    hidden = hidden_documents(kb, account_caller(kb, issuer, :session))
    any(r -> r["kind"] in ("paper", "codebase") && r["target"] in hidden, data["records"]["library"]) &&
        not_permitted("A library item is outside the grant issuer’s access")
    any(r -> r["document"] in hidden, data["records"]["fork_codebases"]) &&
        not_permitted("A linked codebase is outside the grant issuer’s access")
    return data
end

function fork_manifest(kb, key, issuer)
    bytes = codeunits(fork_json(exportable_fork(kb, key, issuer)))
    length(bytes) <= FORK_DATA_LIMIT || error("Project metadata exceeds the transfer limit")
    return json_response((; format=1, kind="project-manifest", project=key, captured_at=now_iso(),
                          object=fork_hash(bytes), size=length(bytes)))
end

function fork_object(kb, key, hash, issuer)
    snapshot = exportable_fork(kb, key, issuer)
    # A grant covers attached media only while this project still refers to it.
    for f in snapshot["media"]
        f["hash"] == hash && return (; hash, size=f["size"])
    end
    bytes = Vector{UInt8}(codeunits(fork_json(snapshot)))
    length(bytes) <= FORK_DATA_LIMIT && fork_hash(bytes) == hash || return HTTP.Response(404)
    return HTTP.Response(200, ["Content-Type"=>"application/octet-stream"], bytes)
end

# Local SQL identifiers come exclusively from FORK_COLUMNS and the fixed relations at each call
# site. Values, including all identifiers from a peer, are bound parameters.
function fork_insert!(kb, table, row; relations...)
    columns = fork_columns(table)
    fields = [columns; String.(collect(keys(relations)))]
    args = Any[something(row[c], missing) for c in columns]
    append!(args, values(relations))
    return insert_row!(kb, "INSERT INTO $table ($(join(fields, ','))) VALUES ($(in_marks(length(fields))))",
                       Tuple(args))
end

function fork_manifest_data(store; client)
    bytes = read_object(store, "manifest"; client, max_bytes=8192)
    bytes === nothing && error("Project manifest is unavailable")
    manifest = JSON.parse(bytes)
    manifest["kind"] == "project-manifest" && manifest["format"] === 1 && manifest["project"] == store.project ||
        error("Unsupported project manifest")
    hash, size = manifest["object"], manifest["size"]
    hash isa String && occursin(PROJECT_STREAM_HASH, hash) && size isa Int && 0 < size <= FORK_DATA_LIMIT ||
        error("Invalid project metadata object")
    raw = read_object(store, "objects/$hash"; client, max_bytes=size)
    raw !== nothing && length(raw) == size || error("Snapshot changed or is incomplete; retry the pull")
    data = JSON.parse(raw)
    data["kind"] == "project" && data["format"] === 1 && data["project"] == store.project ||
        error("Metadata belongs to a different project or format")
    only(data["records"]["projects"])["key"] == store.project || error("Project key differs")
    return manifest, data
end

function fork_download(f, kb, store; client)
    manifest, data = fork_manifest_data(store; client)
    sizes = Dict{String,Int}()
    names = Set{Tuple{String,String}}()
    for entry in data["media"]
        h, name, size = entry["hash"], entry["name"], entry["size"]
        h isa String && occursin(PROJECT_STREAM_HASH, h) && name isa String && media_name(name) == name &&
        size isa Int && 0 < size <= kb.config.media_max_mb * 1024^2 && entry["kept"] isa Bool &&
        entry["added_at"] isa String && entry["added_by"] isa String ||
            error("Invalid project media entry")
        (h, name) in names && error("Duplicate media entry")
        push!(names, (h, name))
        get!(sizes, h, size) == size || error("Conflicting sizes for project media")
    end
    sum(Int128(v) for v in values(sizes); init=Int128(0)) <= FORK_TOTAL_LIMIT ||
        error("Project media exceed the transfer limit")
    for rows in values(data["records"]), row in rows, value in values(row)
        value isa String || continue
        all(m -> (m[1], m[2]) in names, eachmatch(MEDIA_ADDRESS, value)) ||
            error("Project refers to media outside the snapshot")
    end
    return mktempdir() do staging
        for (hash, size) in sizes
            bytes = stream_file_bytes(store, (; hash, size); client, max_bytes=size)
            write(joinpath(staging, hash), bytes)
        end
        return f(manifest, data, staging)
    end
end

# Only references inside the same project describe local dependencies. Keep a cross-project link
# on the exporting origin, even when an unrelated local project happens to use that prefix.
function qualify_fork_links!(data, origin)
    for table in ("task_links", "finding_evidence"), row in data["records"][table]
        kind, target = row["kind"], row["target"]
        kind in ("task", "blocks", "finding") || continue
        key = ref_project(target)
        if key !== nothing && key != data["project"]
            page = kind == "finding" ? "findings" : "projects"
            row["target"] = "$origin/$page#$target"
        end
    end
    sort!(data["records"]["task_links"]; by=r -> (r["task"], r["kind"], r["target"]))
    return data
end

function fork_apply!(kb, data, owner)
    r = fork_identities!(kb, data["records"]; emails=true)
    Set(keys(r)) == Set(String.(keys(FORK_COLUMNS))) || error("Incomplete or unexpected project record groups")
    project = only(r["projects"])
    all(c -> project[c] isa Int && project[c] > 0, ("next_number", "next_finding")) || error("Invalid project counters")
    project["archived"] in (0, 1) || error("Invalid project archive flag")
    pid = fork_insert!(kb, "projects", project; owner_id=owner)
    set_member!(kb, project["key"], owner, "maintainer"; by="Project import")
    milestones = Dict(m["name"] => fork_insert!(kb, "milestones", m; project_id=pid) for m in r["milestones"])
    active = project["active"]
    isnothing(active) || execute!(kb, "UPDATE projects SET active_milestone_id=? WHERE id=?", (milestones[active], pid))
    tasks = Dict{Int,Int}()
    for t in r["tasks"]
        t["number"] isa Int && 0 < t["number"] < project["next_number"] || error("Invalid task number")
        t["status"] in TASK_STATUSES || error("Invalid task status")
        mid = isnothing(t["milestone"]) ? missing : milestones[t["milestone"]]
        id = fork_insert!(kb, "tasks", t; project_id=pid, milestone_id=mid)
        tasks[t["number"]] = id
        index_task_text!(kb, id)
    end
    parents = Dict(t["number"] => t["parent"] for t in r["tasks"])
    # A peer's cyclic parent graph would make the board's tree invalid.
    checked = Set{Int}()
    for (n, p) in parents
        isnothing(p) && continue
        path = Set{Int}()
        node = n
        while node !== nothing && !(node in checked)
            node in path && error("Cyclic task parent")
            push!(path, node)
            node = parents[node]
        end
        union!(checked, path)
        execute!(kb, "UPDATE tasks SET parent_id=? WHERE id=?", (tasks[p], tasks[n]))
    end
    for link in r["task_links"]
        link["kind"] in LINK_KINDS || error("Unknown task link kind")
        fork_insert!(kb, "task_links", link; task_id=tasks[link["task"]])
    end
    events = Dict{Tuple{Int,Int},Int}()
    for e in r["task_events"]
        t, n = e["task"], e["number"]
        n isa Int && n > 0 || error("Invalid event number")
        reply = isnothing(e["reply"]) ? missing : events[(t, e["reply"])]
        id = fork_insert!(kb, "task_events", e; task_id=tasks[t], reply_to=reply)
        events[(t, n)] = id
        e["kind"] in SEARCHED_NOTES && index_note!(kb, tasks[t], id, e["text"])
    end
    for edit in r["task_note_edits"]
        fork_insert!(kb, "task_note_edits", edit; event_id=events[(edit["task"], edit["event"])])
    end
    findings = Dict{Int,Int}()
    for f in r["findings"]
        f["number"] isa Int && 0 < f["number"] < project["next_finding"] || error("Invalid finding number")
        findings[f["number"]] = fork_insert!(kb, "findings", f; project_id=pid, fork_recheck=f["recheck"])
    end
    for table in ("finding_versions", "finding_evidence", "finding_comments"), row in r[table]
        fid = findings[row["finding"]]
        if table == "finding_evidence"
            # Checking a peer's filesystem-backed evidence must never open a destination path.
            foreign = row["kind"] in ("notebook", "code")
            fork_insert!(kb, table, row; finding_id=fid, foreign_basis=Int(foreign))
        else
            fork_insert!(kb, table, row; finding_id=fid)
        end
    end
    for table in ("library", "fork_codebases"), row in r[table]
        fork_insert!(kb, table, row; project_id=pid)
    end
    return pid
end

function fork_grant(kb, token)
    startswith(token, "zpi_") || not_permitted("Invalid project import grant")
    grants = query(kb, """SELECT origin, project, issued_by, read_papers FROM project_import_grants
        WHERE token_hash=? AND expires_at>?""", (secret_hash(token), now_iso()))
    isempty(grants) && not_permitted("Invalid or expired project import grant")
    grant = only(grants)
    can(account_caller(kb, grant.issued_by, :session), "config.edit") ||
        not_permitted("Import grant issuer lost permission")
    return grant
end

function fork_admin(c)
    return c.caller.via == :session && c.caller.admin === nothing || not_permitted("Sign in as the administrator")
end

route!("POST", "/api/federation/import-grants"; need="config.edit") do c
    fork_admin(c)
    body = json_body(c)
    store = ProjectFileStore(body["origin"], body["project"], "")
    token, expires = "zpi_" * new_secret(), iso_in(Day(7))
    read_papers = get(body, "read_papers", true)
    read_papers isa Bool || error("read_papers must be true or false")
    id = insert_row!(c.kb,
                     """INSERT INTO project_import_grants (origin,project,issued_by,token_hash,expires_at,read_papers)
  VALUES (?,?,?,?,?,?)""", (store.origin, store.project, c.caller.user_id, secret_hash(token), expires, read_papers))
    return stream_private(json_response((; id, token, expires_at=expires, origin=store.origin, project=store.project)))
end

route!("GET", "/api/federation/import-grants"; need="config.edit") do c
    fork_admin(c)
    rows = query(c.kb, """SELECT id,origin,project,expires_at,read_papers FROM project_import_grants ORDER BY id""")
    return stream_private(json_response(rows))
end

route!("POST", "/api/federation/import-grants/:id/revoke"; need="config.edit") do c
    fork_admin(c)
    changed!(c.kb, "DELETE FROM project_import_grants WHERE id=?", (c[:id],)) == 1 || not_found("Unknown import grant")
    return (; revoked=true)
end

function check_fork_destination(kb, store, token)
    g = fork_grant(kb, token)
    (g.origin, g.project) == (store.origin, store.project) ||
        not_permitted("Grant is for a different source or project")
    rows = query(kb, """SELECT f.origin,f.snapshot FROM projects p LEFT JOIN project_forks f ON f.project_id=p.id
        WHERE p.key=?""", (store.project,))
    isempty(rows) || isequal(only(rows).origin, store.origin) || throw(Refusal(409, "Project key already exists"))
    return g, isempty(rows) ? nothing : only(rows).snapshot
end

function pull_project!(kb, store, token; client=nothing)
    check_fork_destination(kb, store, token)
    result = fork_download(kb, store; client) do manifest, data, staging
        transaction(kb) do
            grant, previous = check_fork_destination(kb, store, token)
            hash = manifest["object"]
            if previous !== nothing
                previous == hash || throw(Refusal(409, "The fork already exists and the source has changed"))
                return (; created=false, project=store.project, snapshot=hash)
            end
            pid = fork_apply!(kb, qualify_fork_links!(data, store.origin), grant.issued_by)
            for f in data["media"]
                h, n = f["hash"], f["name"]
                path = media_path(kb.config, h)
                if isfile(path)
                    open(fork_hash, path) == h || error("Existing local media do not match their address")
                end
                execute!(kb, """INSERT OR IGNORE INTO media (hash,name,type,size,added_by,added_at)
                    VALUES (?,?,?,?,?,?)""", (h, n, media_type(n), f["size"], f["added_by"], f["added_at"]))
                execute!(kb, "INSERT OR IGNORE INTO fork_media_credits VALUES (?,?,?,?)",
                         (pid, h, f["added_by"], f["added_at"]))
                belongs!(kb, h, store.project)
                f["kept"] &&
                    execute!(kb, "INSERT INTO project_files (project_id,hash,name) VALUES (?,?,?)", (pid, h, n))
            end
            execute!(kb, "INSERT INTO project_forks VALUES (?,?,?,?,?)",
                     (pid, store.origin, hash, manifest["captured_at"], now_iso()))
            # A successful fork must be representable by the target schema, including the public
            # references. Check the reconstructed records before exposing any of them to readers.
            reconstructed = fork_snapshot(kb, store.project; emails=true)
            fork_json(reconstructed) == fork_json(data) || error("Imported project metadata differs from its snapshot")
            # Install verified files before committing the rows that make them visible. A crash can
            # leave an unreferenced blob, safe to reuse by its hash on the next attempt.
            for h in readdir(staging)
                path = media_path(kb.config, h)
                isfile(path) && continue
                mkpath(dirname(path))
                mktemp(dirname(path)) do tmp, io
                    open(input -> write(io, input), joinpath(staging, h))
                    close(io)
                    return mv(tmp, path)
                end
            end
            return (; created=true, project=store.project, snapshot=hash)
        end
    end
    result.created && tasks_changed!()
    return result
end

function same_fork_bytes(path, staged)
    isfile(path) && filesize(path) == filesize(staged) || return false
    return open(path) do local_file
        open(staged) do source_file
            while !eof(source_file)
                chunk = read(source_file, 64 * 1024)
                read(local_file, length(chunk)) == chunk || return false
            end
            return eof(local_file)
        end
    end
end

"Compare the public records, note revisions and addresses, and verify file contents byte for byte."
function verify_project_fork(kb, store; client=nothing)
    fork_download(kb, store; client) do manifest, remote, staging
        local_data, provenance = transaction(kb) do
            return fork_snapshot(kb, store.project; emails=true), fork_provenance(kb, store.project)
        end
        qualify_fork_links!(remote, store.origin)
        fork_identities!(kb, remote["records"]; emails=true)
        counts(s) = Dict(k=>length(v) for (k, v) in s["records"])
        numbers(s) = [(e["task"], e["number"]) for e in s["records"]["task_events"]]
        media = all(readdir(staging)) do h
            path = media_path(kb.config, h)
            return same_fork_bytes(path, joinpath(staging, h))
        end
        origin_matches = provenance !== nothing && provenance.origin == store.origin
        return (; matches=origin_matches && media && fork_json(local_data)==fork_json(remote), origin_matches,
                source_counts=counts(remote), local_counts=counts(local_data),
                numbers_match=numbers(remote)==numbers(local_data),
                media_match=media && remote["media"]==local_data["media"])
    end
end

function fork_provenance(kb, key)
    rows = query(kb, """SELECT f.origin, f.captured_at, f.imported_at, f.snapshot
    FROM project_forks f JOIN projects p ON p.id=f.project_id WHERE p.key=?""", (key,))
    return isempty(rows) ? nothing : only(rows)
end

# The remote caller supplies only the source secret. The destination administrator chose the HTTPS
# origin and project already. A credential for this endpoint has no access to the ordinary API.
function fork_import_response(kb, req; client=nothing, schedule=schedule_fork_papers)
    req.method == "POST" || return HTTP.Response(405, ["Allow"=>"POST"])
    auth = HTTP.header(req, "Authorization", "")
    startswith(auth, "Bearer zpi_") || return HTTP.Response(401)
    try
        token = auth[8:end]
        grant = fork_grant(kb, token)
        length(body_bytes(req)) <= 4096 || return HTTP.Response(413)
        secret = get(json_body(req), "source_token", nothing)
        secret isa String && startswith(secret, "zps_") || return HTTP.Response(400)
        store = ProjectFileStore(grant.origin, grant.project, secret)
        result = pull_project!(kb, store, token; client)
        if result.created && grant.read_papers == 1
            try
                caller = account_caller(kb, grant.issued_by, :session)
                job = task_local_storage(() -> schedule(kb, store.project), :kb_caller, caller)
                return json_response((; result..., reading_job=job))
            catch e
                e isa InterruptException && rethrow()
                return json_response((; result..., reading_job=nothing,
                                      reading_error="Project saved. Resume with zemi read-fork-papers $(store.project)."))
            end
        end
        return json_response((; result..., reading_job=nothing))
    catch e
        e isa InterruptException && rethrow()
        # Neither peer credentials nor arbitrary response contents belong in logs or responses.
        status = e isa Refusal ? e.status : 400
        message = e isa Refusal ? e.msg : "Project import failed; verify source availability and snapshot integrity"
        return json_response((; error=message); status)
    end
end

"Read missing public arXiv papers in the fork's library using this instance's own ingestion pipeline."
function unread_fork_papers(kb, key)
    fork_provenance(kb, key) === nothing && error("This project is not a fork")
    rows = query(kb, """SELECT l.target FROM library l JOIN projects p ON p.id=l.project_id
        WHERE p.key=? AND l.kind='paper' AND NOT EXISTS (SELECT 1 FROM parses x JOIN papers d ON d.id=x.paper_id
        WHERE d.doc_id=l.target) ORDER BY l.target""", (key,))
    return String[r.target for r in rows if is_arxiv_id(r.target)]
end

function read_fork_papers!(kb, key; ingest=ingest!)
    ids = unread_fork_papers(kb, key)
    return isempty(ids) ? [] : ingest(kb, ids)
end

function schedule_fork_papers(kb, key)
    ids = unread_fork_papers(kb, key)
    isempty(ids) && return nothing
    job = start_job("Read library of $key"; ids) do job
        return ingest!(kb, ids; progress=m -> report!(job, m), cancelled=() -> cancelled(job))
    end
    return job.id
end
