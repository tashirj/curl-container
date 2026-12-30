#!/usr/bin/env bash
###############################################################
#
# Copyright (C) 2023 James Fuller, <jim@webcomposite.com>, et al.
#
# SPDX-License-Identifier: curl-container
###############################################################
#
# Create a dev image
#
# ex.
#   > create_dev_image.sh {arch} {base image} {compiler} {deps} {build_opts} {branch or tag} {resultant_image_name} {run_tests}
#

echo "####### creating curl dev image."

# shellcheck source=labels.sh
source "$(dirname "${BASH_SOURCE[0]}")/labels.sh"

# get invoke opts
platform=${1}
dist=${2}
# shellcheck disable=SC2034
compiler_deps=${3}
deps=${4}
build_opts=${5}
branch_or_tag=${6}
image_name=${7}
run_tests=${8}

# set base and platform
if [[ -n "${platform}" ]]; then
  echo "creating with platform=${platform}"
  bdr=$(buildah --platform "${platform}" from "${dist}")
else
  echo "creating ..."
  bdr=$(buildah from "${dist}")
fi

# determine dist package manager
if [[ "$dist" =~ .*"alpine".* ]]; then
  package_manage_update="apk upgrade --no-cache"
  package_manage_add="apk add --no-cache"
fi
if [[ "$dist" =~ .*"fedora".* ]]; then
  package_manage_update="dnf upgrade"
  package_manage_add="dnf -y install"
fi
if [[ "$dist" =~ .*"debian".* ]]; then
  package_manage_update="apt-get update"
  package_manage_add="apt-get -y install"
fi

# install deps using specific dist package manager
# shellcheck disable=SC2086
buildah run "$bdr" ${package_manage_update}
# shellcheck disable=SC2086
buildah run "$bdr" ${package_manage_add} ${deps}

# setup curl source derived from branch or tag
echo "get curl source"
buildah run "$bdr" mkdir /src
if [ "${branch_or_tag:0:4}" = "curl" ]; then
  # its a tag, retrieve release source
  # shellcheck disable=SC2154
  buildah run "$bdr" /usr/bin/curl -L -o curl.tar.gz "https://github.com/curl/curl/releases/download/${branch_or_tag}/curl-${release_tag}.tar.gz"
  buildah run "$bdr" tar -xvf curl.tar.gz
  buildah run "$bdr" rm curl.tar.gz
  buildah run "$bdr" mv curl-"${release_tag}" /src/curl-"${release_tag}"
  buildah config --workingdir /src/curl-"${release_tag}" "$bdr"
else
  # its a branch, retrieve archive source
  buildah run "$bdr" /usr/bin/curl -L -o curl.tar.gz "https://github.com/curl/curl/archive/refs/heads/${branch_or_tag}.tar.gz"
  buildah run "$bdr" tar -xvf curl.tar.gz
  buildah run "$bdr" rm curl.tar.gz
  buildah run "$bdr" mv curl-"${branch_or_tag}" /src/curl-"${branch_or_tag}"
  buildah config --workingdir /src/curl-"${branch_or_tag}" "$bdr"
fi

parallel=$(nproc)
echo "parallel: ${parallel}"

# build curl
buildah run "$bdr" autoreconf -fi
extra_configure_opts=()
build_arch=$(uname -m)
if [[ "${platform}" == "linux/s390x" && "${build_arch}" != "s390x" ]]; then
  # Work around curl/curl-container#44: the runtime getifaddrs() configure
  # probe hangs indefinitely under qemu-user-binfmt for s390x.
  # Distinct --build/--host with CC skips CURL_RUN_IFELSE probes while still
  # compiling natively inside the s390x container.
  host_triplet=$(buildah run "$bdr" cc -dumpmachine)
  extra_configure_opts=(
    "CC=cc"
    "--build=${build_arch}-unknown-linux-gnu"
    "--host=${host_triplet}"
  )
  # Cross-compile mode skips CA bundle auto-detection.
  if [[ "${build_opts}" != *"ca-bundle"* && "${build_opts}" != *"ca-path"* ]]; then
    for candidate in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/ca-bundle.pem; do
      if buildah run "$bdr" test -f "${candidate}"; then
        extra_configure_opts+=("--with-ca-bundle=${candidate}")
        break
      fi
    done
  fi
fi
# shellcheck disable=SC2086
time buildah run "$bdr" ./configure "${extra_configure_opts[@]}" --disable-dependency-tracking ${build_opts}
time buildah run "$bdr" make "-j${parallel}"

# run tests
if [[ $run_tests -eq 1 ]]; then
  buildah run "$bdr" make "-j${parallel}" test
fi

# install curl in /build
buildah run "$bdr" make "-j${parallel}" install DESTDIR="/build"

# label image
set_oci_labels "$bdr" "curl-dev" "minimal dev image for curl" "${release_tag:-${branch_or_tag}}" base

# commit image
buildah commit "$bdr" "${image_name}" # --disable-compression false --squash --sign-by --tls-verify
