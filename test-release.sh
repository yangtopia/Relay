#!/bin/zsh
# Full suite for a local Developer ID build. Never signs, publishes or opens a mic.
set -euo pipefail
cd "${0:A:h}"
if [[ ${1:-} == --records && $# == 1 ]]; then
    for name in v0.7.0 v0.8.0 v1.0.0-before v1.0.0; do
        echo "Checking $name"
        python3 -B Tests/VideoStudy/verify.py "docs/validation/$name.csv"
    done
    exit 0
fi
(( $# == 0 )) || { echo "Usage: ./test-release.sh [--records]" >&2; exit 2; }
mkdir -p build
# An earlier version's journal must not be used as evidence for a new build.
export RELAY_STUDY_DIR=$(mktemp -d "$PWD/build/release-study.XXXXXX")
echo "Writing new results to $RELAY_STUDY_DIR"
./voice-build.sh
./test-video-study.sh 100
./test-sentences.sh --translate
./test-overlap.sh --auto
./test-overlap.sh
./test-overlap.sh --coreml
./test-endpoints.sh
./test-latency.sh --twice
./test-latency.sh --ja --twice
./test-replay.sh
./test-languages.sh --sentence
./test-languages.sh
./test-caption-latency.sh
./test-pipeline.sh --silent-loop
./test-mic-reconnect.sh
./test-speakers.sh
./test-voices.sh
./test-captions.sh
./test-tray.sh
echo "PASS video study and regression suite"
