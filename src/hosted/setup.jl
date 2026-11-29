# The container's environment: Kaimon (for gated workers) and Slate, from the read-only sources mounted at /src.
import Pkg
Pkg.activate("/env")
Pkg.develop([Pkg.PackageSpec(path = "/src/Kaimon/lib/KaimonGate"), Pkg.PackageSpec(path = "/src/Kaimon"),
             Pkg.PackageSpec(path = "/src/KaimonSlate.jl")])
Pkg.instantiate()
Pkg.precompile()
println("container env ready")
