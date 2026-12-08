# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# cosmic-comp 1.12.0 (epoch-1.12.0). The Calico COSMIC session uses this
# version (docs/compositors.md). It replaces the source and the Cargo
# dependencies of the nixpkgs package; the build steps stay the same.
{ cosmic-comp, fetchFromGitHub }:

cosmic-comp.overrideAttrs (finalAttrs: old: {
  version = "1.12.0";
  src = fetchFromGitHub {
    owner = "pop-os";
    repo = "cosmic-comp";
    tag = "epoch-${finalAttrs.version}";
    hash = "sha256-nQkA1iPz4/qKVTDKYSRKy8l5bq56NNFmhiiNkfhuURc=";
  };
  cargoHash = "sha256-8wGdRDw9lkWZfUoDJlkAYkn3YO03Hpvt7QiONuzFggM=";
  # Cargo.toml sets lto = "fat". Linking then uses over 9 GiB of memory and
  # swaps in a 4 GiB nix-daemon cgroup.
  env = (old.env or { }) // {
    CARGO_PROFILE_RELEASE_LTO = "false";
  };
  doCheck = false;
})
