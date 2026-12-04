#!/bin/bash

# https://docs.github.com/en/actions/security-guides/automatic-token-authentication#permissions-for-the-github_token
# actions里面的`${{ secrets.GITHUB_TOKEN }}`似乎没有权限创建变量，所以这里需要用自己的token
# https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/creating-a-personal-access-token

GITHUB_ACTIONS_API_URL="https://api.github.com/repos/${GITHUB_OWNER:-}/${GITHUB_CURRENT_REPO:-}/actions"
GITHUB_VARIABLES_API_URL="$GITHUB_ACTIONS_API_URL/variables"

CURL_VERBOSE=${CURL_VERBOSE:--sS}

extractVariableValue() {
  local json="${1:-}"
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$json" | jq -r '.value // empty'
  else
    printf '%s' "$json" | grep -oi '"value"[[:space:]]*:[[:space:]]*"[^"]*"' | sed -E 's/^"value"[[:space:]]*:[[:space:]]*"(.*)"$/\1/'
  fi
}

buildNameValueJson() {
  local name="${1:-}"
  local value="${2:-}"
  if command -v jq >/dev/null 2>&1; then
    jq -cn --arg name "$name" --arg value "$value" '{name: $name, value: $value}'
  else
    printf '{"name":"%s","value":"%s"}\n' "$name" "$value"
  fi
}

_githubVariableRequest() {
  local method="$1"
  local url="$2"
  local expected_code="$3"
  local action_label="$4"
  local data="${5:-}"

  if [[ -z "${GITHUB_API_TOKEN:-}" ]]; then
    echo "❌ ${action_label} 失败: GITHUB_API_TOKEN 为空" >&2
    return 1
  fi

  local body_file
  body_file=$(mktemp) || return 1

  local -a curl_args=(
    -L
    -o "$body_file"
    -w "%{http_code}"
    -X "$method"
    -H "Accept: application/vnd.github+json"
    -H "Authorization: Bearer $GITHUB_API_TOKEN"
    -H "X-GitHub-Api-Version: 2022-11-28"
  )
  if [[ -n "${CURL_VERBOSE:-}" ]]; then
    local -a verbose_args=()
    read -r -a verbose_args <<< "$CURL_VERBOSE"
    curl_args=("${verbose_args[@]}" "${curl_args[@]}")
  fi
  if [[ -n "$data" ]]; then
    curl_args+=(-d "$data")
  fi

  local code=""
  local curl_status=0
  code=$(curl "${curl_args[@]}" "$url") || curl_status=$?

  local body=""
  if [[ -f "$body_file" ]]; then
    body=$(cat "$body_file")
    rm -f "$body_file"
  fi

  if [[ "$curl_status" -ne 0 ]]; then
    echo "❌ ${action_label} 请求失败 (curl exit ${curl_status}, HTTP ${code:-N/A}): ${body}" >&2
    return 1
  fi

  if [[ "$code" != "$expected_code" ]]; then
    echo "❌ ${action_label} 失败: HTTP ${code} (期望 ${expected_code}), 响应: ${body}" >&2
    return 1
  fi

  _GITHUB_LAST_CODE="$code"
  _GITHUB_LAST_BODY="$body"
  return 0
}

createVariable() {
  # https://docs.github.com/en/rest/actions/variables?apiVersion=2022-11-28#create-a-repository-variable
  local name="${1:-}"
  local value="${2:-}"
  if [[ -z "$name" ]]; then
    echo "❌ createVariable 失败: 变量名不能为空" >&2
    return 1
  fi
  local data
  data=$(buildNameValueJson "$name" "$value") || return 1
  _githubVariableRequest "POST" "$GITHUB_VARIABLES_API_URL" "201" "createVariable(${name})" "$data" || return 1
  # Status: 201
  printf '%s\n' "$_GITHUB_LAST_CODE"
}

updateVariable() {
  # https://docs.github.com/en/rest/actions/variables?apiVersion=2022-11-28#update-a-repository-variable
  local name="${1:-}"
  local value="${2:-}"
  if [[ -z "$name" ]]; then
    echo "❌ updateVariable 失败: 变量名不能为空" >&2
    return 1
  fi
  local data
  data=$(buildNameValueJson "$name" "$value") || return 1
  _githubVariableRequest "PATCH" "${GITHUB_VARIABLES_API_URL}/${name}" "204" "updateVariable(${name})" "$data" || return 1
  # Status: 204
  printf '%s\n' "$_GITHUB_LAST_CODE"
}

getVariable() {
  # https://docs.github.com/en/rest/actions/variables?apiVersion=2022-11-28#get-a-repository-variable
  local name="${1:-}"
  if [[ -z "$name" ]]; then
    echo "❌ getVariable 失败: 变量名不能为空" >&2
    return 1
  fi
  _githubVariableRequest "GET" "${GITHUB_VARIABLES_API_URL}/${name}" "200" "getVariable(${name})" || return 1
  # {
  #   "name": "USERNAME",
  #   "value": "octocat",
  #   "created_at": "2021-08-10T14:59:22Z",
  #   "updated_at": "2022-01-10T14:59:22Z"
  # }
  local value
  if ! value=$(extractVariableValue "$_GITHUB_LAST_BODY"); then
    echo "❌ getVariable(${name}) 解析 JSON 失败: ${_GITHUB_LAST_BODY}" >&2
    return 1
  fi
  printf '%s\n' "$value"
}