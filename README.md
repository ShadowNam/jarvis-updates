# jarvis-updates

The version feed for the owner's Jarvis builds. Jarvis reads `latest.json` about once a day to say when a
newer version is out; only the version number in it is used. The builds themselves live in a private repository.

Updated when a release is published (`.github/workflows/version-feed.yml` in the Jarvis repository, or
`.github/scripts/version-feed.sh <version>` by hand).
