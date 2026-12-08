#!/usr/bin/env bash
#
# One-time setup: allow web browsers (the Flutter web app) to load images from the
# media storage bucket. Without this, GCS returns no Access-Control-Allow-Origin
# header and every <img>/cached_network_image fetch is blocked by the browser on web,
# showing broken-image placeholders in the Media library and product images.
#
# This is BUCKET-level config (covers existing + future uploads). It is NOT applied by
# `firebase deploy` (firebase.json only deploys storage.rules), so run this manually.
# Re-run only if the bucket is ever recreated.
#
# Requires: authenticated as a principal with Storage Admin on the sheez project.
#   gcloud auth login
#   gcloud config set project sheez
#
set -euo pipefail

BUCKET="gs://sheez-app.firebasestorage.app"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CORS_FILE="$REPO_ROOT/cors.json"

echo "Applying CORS from $CORS_FILE to $BUCKET ..."
gcloud storage buckets update "$BUCKET" --cors-file="$CORS_FILE"

echo
echo "Done. Current bucket CORS:"
gcloud storage buckets describe "$BUCKET" --format="value(cors_config)"
