@zset "project file stream over HTTPS" begin
    H = K.HTTP
    source = open_kb(temp_config(shared = shared_config()))
    target = open_kb(temp_config())
    K.ensure_roles!(source)
    uid = K.sign_in!(source, source.config.shared, "Campus", "boss"; email = "boss@example.org", verified = true)
    session = K.start_session!(source, uid, source.config.shared)
    headers = ["Cookie" => "$(K.SESSION_COOKIE)=$session", "X-Zemi" => "1"]
    as_user(method, path) = K.respond_shared(source, H.Request(method, path, headers))
    issue = "/api/projects/LAKE/stream-grants"
    for key in ("LAKE", "MOSS")
        K.create_project!(source, key; key, by = K.person("Fern"), owner = uid)
    end
    K.create_project!(target, "Lake"; key = "LAKE", by = K.person("Fern"))
    bytes = UInt8[0x89, 0x50, 0x4e, 0x47, 0x00, 0xff, 0x80]
    file = K.add_media!(source, bytes, "figure.png"; by = "Fern", project = "LAKE", keep = true)
    K.add_media!(source, bytes, "second-name.png"; by = "Fern", project = "LAKE", keep = true)
    private = K.add_media!(source, UInt8[0x01], "other.png"; by = "Fern", project = "MOSS", keep = true)
    staged = K.add_media!(source, UInt8[0x02], "staged.png"; by = "Fern", project = "LAKE")
    grant_response = as_user("POST", issue)
    @test grant_response.status == 200
    grant = K.JSON.parse(grant_response.body)
    @test grant["scope"] == "project:LAKE:read"
    base = "/federation/v1/projects/LAKE"
    get_as(path, token = grant["token"]) = K.respond_shared(source, H.Request("GET", path, ["Authorization" => "Bearer $token"]))
    @test get_as("$base/files", "").status == 401
    @test get_as(replace("$base/files", "LAKE" => "MOSS")).status == 401
    @test get_as("/api/projects").status == 401
    @test get_as("$base/objects/$(private.hash)").status == 404
    @test get_as("$base/objects/$(staged.hash)").status == 404
    @test !occursin(grant["token"], String(as_user("GET", issue).body))
    @test H.header(grant_response, "Cache-Control") == "private, no-store"
    ordinary = K.create_token!(source, uid; name = "fixture").token
    @test get_as("$base/files", ordinary).status == 401
    @test K.respond_shared(source, H.Request("POST", issue, ["Authorization" => "Bearer $ordinary"])).status == 403
    @test K.respond_shared(source, H.Request("POST", issue, ["Cookie" => "$(K.SESSION_COOKIE)=$session"])).status == 403
    K.add_test_account!(source, "Second administrator"; roles = ["Admin"])
    K.set_roles!(source, uid, ["Reader"])
    @test get_as("$base/files").status == 401
    K.set_roles!(source, uid, ["Admin"])
    K.execute!(source, "UPDATE project_stream_grants SET expires_at = ? WHERE id = ?", ("2000-01-01", grant["id"]))
    @test get_as("$base/files").status == 401
    K.execute!(source, "UPDATE project_stream_grants SET expires_at = ? WHERE id = ?", (grant["expires_at"], grant["id"]))
    @test get_as("$base/files").status == 200

    mktempdir() do dir
        # A fresh test certificate whose trust is confined to this HTTP client.
        key, crt = joinpath(dir, "test.key"), joinpath(dir, "test.crt")
        run(pipeline(`openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost -addext subjectAltName=IP:127.0.0.1 -keyout $key -out $crt`; stderr = devnull))
        listener = H.TLS.listen("tcp", "127.0.0.1:0", H.TLS.Config(cert_file = crt, key_file = key, verify_peer = false))
        server = H.serve!(req -> K.respond_shared(source, req), listener)
        try
            origin = "https://127.0.0.1:$(H.port(server))"
            store = K.ProjectFileStore(origin, "LAKE", grant["token"])
            @test !occursin(grant["token"], repr(store))
            @test_throws ArgumentError K.ProjectFileStore(replace(origin, "https" => "http"), "LAKE", grant["token"])
            client = H.Client(transport = H.Transport(tls_config = H.TLS.Config(ca_file = crt)))
            files = K.stream_files(store; client)
            @test [f.name for f in files] == ["figure.png", "second-name.png"]
            for f in files
                received = K.stream_file_bytes(store, f; client)
                @test received == bytes
                local_file = K.add_media!(target, received, f.name; by = "Fern", project = "LAKE", keep = true)
                @test local_file.address == "media/$(f.hash)/$(f.name)"
                @test read(K.media_path(target.config, local_file.hash)) == bytes
            end
            @test K.verify_project_files(target, store; client).matches
            write(K.media_path(target.config, file.hash), reverse(bytes))
            @test !K.verify_project_files(target, store; client).matches
            write(K.media_path(source.config, file.hash), reverse(bytes))
            @test get_as("$base/objects/$(file.hash)").status == 500
            write(K.media_path(source.config, file.hash), bytes)
            close(client)
            @test as_user("POST", "$issue/$(grant["id"])/revoke").status == 200
            @test get_as("$base/objects/$(file.hash)").status == 401
        finally
            close(server)
        end
    end
    close(source)
    close(target)
end
