# This is a renovate-friendly source of Docker images.
FROM davidanson/markdownlint-cli2:v0.25.0@sha256:b08223e17462fa15145e5ec429cd965cda4f9bc006ead6cd4dacc7de1a4edb06 AS markdownlint
FROM lycheeverse/lychee:sha-3a09227-alpine@sha256:5853bd7c283663a1200dbb15924a5047f8d4c50adfa7a4c212a94f04bbac831c AS lychee
FROM otel/build-protobuf:0.26.0@sha256:ea0af87838dbd1cc5e00ce681f1db7345e2594668bebd52ae5e96d2575cbbb5c AS build-protobuf
FROM bufbuild/buf:1.76.0@sha256:d81ef436d89faaffda2f5241ebccc9e4a5a9c3aed626a2dab1a54086b01487ed AS bufbuild
