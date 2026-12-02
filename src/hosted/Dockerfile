# The image a hosted project's hub runs in (see hosted_containers.jl): Julia, git (a notebook imported
# from a bundle can be a checkout of its repository), and Chromium for what Slate draws in a browser
# (decks as presented, slide captures, videos). The container is the sandbox, read-only and without
# capabilities, so Chromium runs without its own, which needs them.
FROM julia:1.13
RUN apt-get update \
 && apt-get install -y --no-install-recommends chromium fonts-liberation fonts-dejavu-core fonts-noto-color-emoji git openssh-client \
 && rm -rf /var/lib/apt/lists/* \
 && printf '#!/bin/sh\nexec /usr/bin/chromium --no-sandbox --disable-dev-shm-usage "$@"\n' > /usr/local/bin/slate-chromium \
 && chmod 755 /usr/local/bin/slate-chromium
ENV KAIMONSLATE_CHROME=/usr/local/bin/slate-chromium
