{{ range $type := list "Patch" "Minor" }}
---
name: Bump python3 version ({{ $type }})

scms:
  default:
    kind: github
    spec:
      user: "{{ $.github.user }}"
      email: "{{ $.github.email }}"
      owner: "{{ $.github.owner }}"
      repository: "{{ $.github.repository }}"
      token: "{{ requiredEnv $.github.token }}"
      username: "{{ $.github.username }}"
      branch: "{{ $.github.branch }}"

sources:
  currentLine:
    kind: yaml
    name: Retrieve the current Python3 line (3.x without patch)
    spec:
      file: ./provisioning/tools-versions.yml
      key: $.python3_version
    transformers:
      - findsubmatch:
          pattern: '^(\d*)\.(\d*).*'
          capturepattern: '\1.\2'
  {{ if eq (lower $type) "patch" }}
  lastVersion:
    kind: json
    name: Get the latest patch version for the current python3 line ({{ source "currentLine" }})
    spec:
      file: https://endoflife.date/api/python.json
      engine: dasel/v3
      key: 'filter(cycle=="{{ source "currentLine" }}").map(latest)[0]'
  {{ else }}
  lastVersion:
    kind: json
    name: Get the latest python3 version
    spec:
      file: https://endoflife.date/api/python.json
      engine: dasel/v3
      key: 'map(latest)[0]'
  strippedLastVersion:
    kind: shell
    name: Get the latest python3 "stripped" (major.minor) version
    spec:
      command: echo {{ source "lastVersion" }}
    transformers:
      - findsubmatch:
          pattern: '^(\d*)\.(\d*).*'
          capturepattern: '\1.\2'
  {{ end }}

conditions:
  {{ if ne (lower $type) "patch" }}
  checkLastVersionIsNotCurrentLine:
    kind: shell
    name: Check if {{ source "strippedLastVersion" }} is not the last version (patch manifest already takes care of this)
    disablesourceinput: true  # Do not pass source as argument to the command line
    spec:
      command: '[[ "{{ source "currentLine" }}" != "{{ source "strippedLastVersion" }}" ]] || { echo "Same minor version: nothing to do." && exit 1; }'
  {{ end }}
  checkChocolateyPackage:
    kind: file
    name: Check if {{ source "lastVersion" }} is available as a Chocolatey package
    disablesourceinput: true  # Do not pass source as argument to the command line
    spec:
      file: https://community.chocolatey.org/packages/python3/{{ source "lastVersion" }}
      matchpattern: 'Package Approved'
  checkPythonSourceAvailable:
    kind: shell
    name: Check if {{ source "lastVersion" }} exists as a source tarball on python.org
    disablesourceinput: true
    spec:
      command: curl --silent --show-error --fail --head https://www.python.org/ftp/python/{{ source "lastVersion" }}/Python-{{ source "lastVersion" }}.tgz

targets:
  updateVersionInAnsibleTests:
    name: Bump `python3` version in Ansible expected versions to `{{ source "lastVersion" }}`
    sourceid: lastVersion
    kind: yaml
    spec:
      file: tests/ansible/expected-versions.yml
      key: "$.python3_version"
    scmid: default
  updateCurrentLineInAnsibleTests:
    name: Bump `python3` executable path in Ansible Linux tests to `{{ source "currentLine" }}`
    sourceid: currentLine
    kind: yaml
    transformers:
      - addprefix: '/usr/local/bin/python'
    spec:
      file: tests/ansible/expected-versions.yml
      key: "$.python3_executable_path"
    scmid: default
  updatePythonExecutablePathInPacker:
    name: Bump `python3` executable path in Packer variables to `{{ source "currentLine" }}`
    sourceid: currentLine
    kind: hcl
    transformers:
      - addprefix: '/usr/local/bin/python'
    spec:
      file: variables.pkr.hcl
      path: "variable.python3_executable_path.default"
    scmid: default

actions:
  patchBumps:
    kind: github/pullrequest
    title: 'feat: bump `python3` ({{ lower $type }}) version to `{{ source "lastVersion" }}`'
    scmid: default
    spec:
      labels:
        - enhancement
        - python3
        - linux
        - windows
        - {{ (lower $type) }}-bump
...
{{ end }}
