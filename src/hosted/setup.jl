# The container's environment: Kaimon (for gated workers) and Slate. An image that carries it ready,
# in `HUB_PREBUILT` (by default /opt/hub/env) with its packages compiled in the depot beside it that the
# hub's depot path ends with, gives it to the project as it is: nothing is installed or compiled. Without
# one it is made from the read-only sources mounted at /src, as it is when that image is built
# (`HUB_ENV=/opt/hub/env`).
import Pkg
env = get(ENV, "HUB_ENV", "/env")
ready = get(ENV, "HUB_PREBUILT", "/opt/hub/env")
manifests(dir) = filter(f -> startswith(f, "Manifest") && endswith(f, ".toml"), readdir(dir))
if env != ready && isdir(ready) && !isempty(manifests(ready))
    mkpath(env)
    foreach(f -> rm(joinpath(env, f); force = true), manifests(env))
    for f in ("Project.toml", manifests(ready)...)
        cp(joinpath(ready, f), joinpath(env, f); force = true)
        chmod(joinpath(env, f), 0o644)
    end
    Pkg.activate(env)
    Pkg.instantiate()
else
    Pkg.activate(env)
    Pkg.develop([Pkg.PackageSpec(path = "/src/Kaimon/lib/KaimonGate"), Pkg.PackageSpec(path = "/src/Kaimon"),
                 Pkg.PackageSpec(path = "/src/KaimonSlate.jl")])
    Pkg.instantiate()
    Pkg.precompile()
end
println("container env ready")
