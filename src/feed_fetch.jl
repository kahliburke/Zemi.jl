import Downloads

const FEED_BYTES = 4 * 1024^2

function feed_url(value)
    s = strip(value)
    ncodeunits(s) <= 2000 && !occursin(r"[\s\\\x00-\x1f\x7f]", s) || error("Invalid feed URL")
    u = HTTP.URI(s)
    scheme = lowercase(u.scheme)
    scheme in ("http", "https") && isempty(u.userinfo) && isempty(u.fragment) &&
        occursin(r"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]+$"i, u.host) &&
        (isempty(u.port) || u.port == (scheme == "https" ? "443" : "80")) ||
        error("Use a public HTTP or HTTPS feed URL with a DNS name and its standard port")
    return string(HTTP.URI(u; scheme, host = lowercase(u.host), port = nothing))
end

# Only connect to globally routable addresses. Pin the checked DNS answer for
# the actual connection while keeping the hostname for TLS and the Host header.
function feed_public(ip::IPv4)
    a, b, c = ip.host >> 24, (ip.host >> 16) & 0xff, (ip.host >> 8) & 0xff
    return !(a in (0, 10, 127) || a >= 224 || (a == 100 && 64 <= b <= 127) ||
        (a == 169 && b == 254) || (a == 172 && 16 <= b <= 31) ||
        (a == 192 && (b == 168 || (b == 0 && c in (0, 2)) || (b == 88 && c == 99))) ||
        (a == 198 && (b in (18, 19) || (b == 51 && c == 100))) ||
        (a == 203 && b == 0 && c == 113) || ip == ip"168.63.129.16")
end

function feed_public(ip::IPv6)
    prefix = ip.host >> 96
    return prefix >> 29 == 1 && !(0x20010000 <= prefix <= 0x200101ff || prefix == 0x20010db8 ||
           prefix >> 16 == 0x2002 || prefix >> 12 == 0x3fff0)
end

function fetch_personal_feed(url)
    curl = Downloads.Curl
    for hop in 0:4
        url = feed_url(url)
        u = HTTP.URI(url)
        addresses = filter(feed_public, Sockets.getalladdrinfo(u.host))
        isempty(addresses) && error("Feed host has no public address")
        ip = first(addresses)
        addr = ip isa IPv6 ? "[$ip]" : string(ip)
        port = u.scheme == "https" ? 443 : 80
        pins = curl.curl_slist_append(C_NULL, "$(u.host):$port:$addr")
        pins == C_NULL && error("Could not prepare feed connection")
        downloader = Downloads.Downloader(grace = 0)
        downloader.easy_hook = function(easy, _)
            for (option, value) in ((curl.CURLOPT_RESOLVE, pins), (curl.CURLOPT_PROXY, ""),
                    (curl.CURLOPT_NETRC, 0), (curl.CURLOPT_FOLLOWLOCATION, false),
                    (curl.CURLOPT_MAXFILESIZE_LARGE, Int64(FEED_BYTES)))
                curl.setopt(easy, option, value) == 0 || error("Could not configure feed connection")
            end
        end
        output = IOBuffer()
        response = try
            Downloads.request(url; downloader, output, timeout = 20)
        finally
            curl.curl_slist_free_all(pins)
        end
        if response.status in (301, 302, 303, 307, 308)
            location = findfirst(h -> lowercase(first(h)) == "location", response.headers)
            location === nothing && error("Feed redirect has no destination")
            url = string(HTTP.URIs.resolvereference(u, HTTP.URI(last(response.headers[location]))))
            continue
        end
        response.status == 200 || error("Feed returned HTTP $(response.status)")
        return (; xml = String(take!(output)), url)
    end
    error("Too many feed redirects")
end
