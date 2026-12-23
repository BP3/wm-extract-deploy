############################################################################
#
# Licensed Materials - Property of BP3
#
# Web Modeler Extract Deploy (WMED)
#
# Copyright © BP3 Global Inc. 2024. All Rights Reserved.
# This software is subject to copyright protection under
# the laws of the United States and other countries.
#
############################################################################

# The image is built in three stages, so that it carries a software bill of materials (SBOM) of itself (#151):
# - app: the image itself
# - sbom: Syft lists everything in app's filesystem (Alpine packages, Python and the pip packages) as SPDX JSON
# - the final stage: app, plus that SBOM at /sbom.json, which the 'sbom' mode prints

FROM python:3.15.3-alpine3.25 AS app

RUN addgroup --gid 1000 bp3 && \
    adduser --uid 1000 --ingroup bp3 --home /home/bp3user --shell /bin/sh --disabled-password bp3user

RUN --mount=type=bind,source=requirements.txt,target=/tmp/requirements.txt \
    apk add --no-cache git openssh && \
    pip install --requirement /tmp/requirements.txt

WORKDIR /app
COPY --chown=bp3user:bp3 LICENSE .
COPY --chmod=755 docker-entrypoint.sh .
COPY --chown=bp3user:bp3 python/*.py scripts/
COPY --chown=bp3user:bp3 --chmod=755 scripts/*.sh scripts/

USER bp3user

VOLUME /local
WORKDIR /local

ENTRYPOINT ["/app/docker-entrypoint.sh"]
CMD ["help"]

# Syft's image has no shell, so it's run in exec form, with app's filesystem mounted
FROM anchore/syft:v1.58.0 AS sbom
RUN --mount=type=bind,from=app,target=/image \
    ["/syft", "scan", "dir:/image", "--source-name", "wm-extract-deploy", "--output", "spdx-json=/sbom.json"]

FROM app
COPY --from=sbom /sbom.json /sbom.json
