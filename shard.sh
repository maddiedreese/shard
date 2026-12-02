#!/bin/bash
set -euo pipefail

project_dir=$(cd -- "$(dirname -- "$0")" && pwd -P)
tag=b12776-mix-ef2df21
archive="app-$tag-windows-x64-cpu.zip"
archive_hash=505437a83be5942078e7c0947d4dcec780797e8428fbc7b8ef58a64310725172
mac_ip=${SHARD_MAC_IP:-10.42.8.10}
prefix_length=${SHARD_PREFIX_LENGTH:-24}
ipv4_octet='(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])'
ipv4_pattern="^(${ipv4_octet}[.]){3}${ipv4_octet}$"
key="$HOME/.ssh/shard_ed25519"
cache="$HOME/shard/worker-packages"

usage() {
    cat <<'EOF'
Usage:
  ./shard.sh share [MAC_WIFI_IP]      Share the Windows setup in a browser over Wi-Fi
  ./shard.sh usb /Volumes/YOUR_USB    Prepare a USB drive for Windows setup
  ./shard.sh check 1 2                Check that Windows setup and SSH login work
  ./shard.sh deploy 1 2               Install the worker runtime on laptops 1 and 2
  ./shard.sh start 1 2                Start both workers and leave this Terminal open
  ./shard.sh gemma [1 2 ...]          Run the Gemma test on the selected workers (default: 1 2)
  ./shard.sh nemotron [1 2 ...]       Run the 253B experiment (default: 1 2 3 4 5)
  ./shard.sh status 1 2               Check which workers are listening
  ./shard.sh stop 1 2                 Stop the selected workers

Workers can be IPv4 addresses or default-network shortcuts (1 through 244).
Use 'all' for the original laptop numbers 1 through 11.
Set SHARD_MAC_IP and SHARD_PREFIX_LENGTH for a custom wired network.
Set SHARD_OFFLINE=1 to run inference with a cached model.
EOF
}

ip_for() {
    if [[ $1 =~ ^[1-9][0-9]{0,2}$ ]] && (( $1 <= 244 )); then
        printf '10.42.8.%s' "$((10 + $1))"
    elif [[ $1 =~ $ipv4_pattern ]]; then
        printf '%s' "$1"
    else
        printf 'Invalid worker number or IPv4 address: %s\n' "$1" >&2
        return 2
    fi
}

remote_action() {
    local action=$1 ip=$2 command encoded
    command="& (Join-Path \$env:USERPROFILE 'Worker-Action.ps1') -Action '$action' -WorkerIp '$ip' -Tag '$tag'"
    encoded=$(printf '%s' "$command" | iconv -f UTF-8 -t UTF-16LE | base64 | tr -d '\n')
    ssh -n -b "$mac_ip" "${ssh_options[@]}" "shardworker@$ip" \
        "powershell.exe -NoProfile -NonInteractive -OutputFormat Text -ExecutionPolicy Bypass -EncodedCommand $encoded"
}

write_windows_launcher() {
    local destination=$1 number=${2:-}
    {
        printf '%s\r\n' '@echo off' 'setlocal'
        printf 'set "SHARD_WORKER=%s"\r\n' "$number"
        printf 'set "SHARD_MAC_IP=%s"\r\n' "$mac_ip"
        printf 'set "SHARD_PREFIX_LENGTH=%s"\r\n' "$prefix_length"
        while IFS= read -r line; do printf '%s\r\n' "$line"; done <<'EOF'
title shard Windows Setup
for %%F in (Run-Setup.ps1 Setup-Worker.ps1 shard_ed25519.pub) do if not exist "%~dp0%%F" (
    echo This launcher needs %%F. Use Extract All on the ZIP and open the extracted shard-setup folder.
    pause
    exit /b 1
)
set "SHARD_SETUP=%~dp0Run-Setup.ps1"
set "SHARD_LOG=%~dp0shard-setup.log"
echo Starting shard setup. Approve the administrator prompt and leave this window open.
echo Starting shard setup on %date% at %time% > "%SHARD_LOG%"
if errorlevel 1 (
    echo Could not create the setup log. Extract the ZIP into your Downloads folder, then try again.
    pause
    exit /b 1
)
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -Command "$quoted = '{0}{1}{0}'; $quote = [char]34; $setupArgs = @('-NoLogo','-NoProfile','-STA','-ExecutionPolicy','Bypass','-File',($quoted -f $quote, $env:SHARD_SETUP),'-LogPath',($quoted -f $quote, $env:SHARD_LOG),'-MacIp',$env:SHARD_MAC_IP,'-PrefixLength',$env:SHARD_PREFIX_LENGTH); if ($env:SHARD_WORKER) { $setupArgs += @('-WorkerNumber',$env:SHARD_WORKER) }; try { $run = Start-Process (Join-Path $PSHOME 'powershell.exe') -Verb RunAs -WindowStyle Normal -ArgumentList $setupArgs -Wait -PassThru -ErrorAction Stop; if ($null -eq $run.ExitCode) { throw 'Windows did not report the PowerShell exit code.' }; exit $run.ExitCode } catch { Add-Content -LiteralPath $env:SHARD_LOG -Value $_.Exception.Message; throw }"
set "SHARD_RESULT=%ERRORLEVEL%"
if "%SHARD_RESULT%"=="0" (
    echo Ready. Windows setup finished. You can check it from the MacBook.
) else (
    echo Setup failed with exit code %SHARD_RESULT%. Check shard-setup.log in this folder.
    >> "%SHARD_LOG%" echo Setup process exit code: %SHARD_RESULT%
    start "" notepad.exe "%SHARD_LOG%"
)
pause
exit /b %SHARD_RESULT%
EOF
    } > "$destination"
}

prepare_windows_setup() {
    local kit=$1
    mkdir -p "$HOME/.ssh"
    if [[ ! -f "$key" && ! -f "$key.pub" ]]; then
        ssh-keygen -t ed25519 -f "$key" -C shard-macbook
    fi
    if [[ ! -f "$key" || ! -f "$key.pub" ]]; then
        printf 'The shard SSH key pair is incomplete in ~/.ssh.\n' >&2
        return 1
    fi

    local number launcher
    mkdir -p "$kit"
    cp "$project_dir/Run-Setup.ps1" "$project_dir/Setup-Worker.ps1" "$key.pub" "$kit/"
    write_windows_launcher "$kit/Setup-Worker.cmd"
    for number in {1..11}; do
        launcher=$(printf 'Laptop-%02d.cmd' "$number")
        write_windows_launcher "$kit/$launcher" "$number"
    done
}

share_setup() (
    local wifi_ip=${1:-} wifi_device share_dir
    if [[ -z "$wifi_ip" ]]; then
        wifi_device=$(networksetup -listallhardwareports 2>/dev/null |
            awk '/^Hardware Port: (Wi-Fi|AirPort)$/ { getline; print $2; exit }') || wifi_device=
        if [[ -n "$wifi_device" ]]; then
            wifi_ip=$(ipconfig getifaddr "$wifi_device" 2>/dev/null) || wifi_ip=
        fi
    fi
    if [[ ! "$wifi_ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        printf 'Find the MacBook Wi-Fi IP in System Settings > Wi-Fi > Details > TCP/IP and run: bash shard.sh share MAC_WIFI_IP\n' >&2
        return 1
    fi
    if ! python3 -c 'import http.server' >/dev/null 2>&1; then
        printf 'Python 3 is needed on the MacBook to serve the setup ZIP.\n' >&2
        return 1
    fi

    share_dir=$(mktemp -d)
    trap 'rm -rf -- "$share_dir"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    prepare_windows_setup "$share_dir/shard-setup"
    mkdir "$share_dir/public"
    (
        cd "$share_dir"
        zip -q -r public/shard-windows-setup.zip shard-setup
    )
    cat > "$share_dir/public/index.html" <<'EOF'
<!doctype html>
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>shard Windows setup</title>
<main>
  <h1>shard Windows setup</h1>
  <p><a href="shard-windows-setup.zip" download>Download Windows setup ZIP</a></p>
  <ol>
    <li>Connect the laptop to the Ethernet switch.</li>
    <li>Open Downloads, right-click the ZIP, and select <strong>Extract All</strong>.</li>
    <li>Open <strong>shard-setup</strong>, double-click the launcher matching the laptop number, and approve the administrator prompt. Wait for <strong>Ready</strong> or an error.</li>
    <li>Use <strong>Setup-Worker.cmd</strong> to enter any worker IPv4 address or a number above 11.</li>
  </ol>
  <p>If Windows fails to add OpenSSH Server with error <code>0x800F0950</code>, install the <a href="https://github.com/PowerShell/Win32-OpenSSH/releases/download/10.4.0.0p1-Preview/OpenSSH-Win64-v10.4.0.0.msi">Microsoft OpenSSH x64 preview installer</a> with its default options, then run the shard launcher again.</p>
</main>
</html>
EOF
    printf '\nOpen this link on the Windows laptops: http://%s:8765/\n' "$wifi_ip"
    printf 'Leave this Terminal open during setup. Press Control+C to stop sharing.\n\n'
    python3 -m http.server 8765 --bind "$wifi_ip" --directory "$share_dir/public"
)

fetch_archive() {
    mkdir -p "$cache"
    if [[ ! -f "$cache/$archive" ]]; then
        curl -fL --retry 2 "https://github.com/unslothai/llama.cpp/releases/download/$tag/$archive" \
            -o "$cache/$archive.part"
        printf '%s  %s\n' "$archive_hash" "$cache/$archive.part" | shasum -a 256 -c -
        mv "$cache/$archive.part" "$cache/$archive"
    fi
    printf '%s  %s\n' "$archive_hash" "$cache/$archive" | shasum -a 256 -c -
}

run_inference() (
    local model=$1
    shift
    local llama=${LLAMA_CLI:-"$HOME/shard/llama-$tag/llama-cli"}
    local workers='' devices='' split='' fit_target=1536
    local ip endpoint index=0
    for ip in "$@"; do
        endpoint="$ip:50052"
        workers+="${workers:+,}$endpoint"
        devices+="${devices:+,}RPC$index"
        split+="${split:+,}1"
        fit_target+=,512
        index=$((index + 1))
    done
    local mac_archive="llama-$tag-bin-macos-arm64.tar.gz"
    local mac_hash=e64e3dc64b31ea5cbf8f9bd965b8074371f5fe9a884e40d0b9f94618e253518d
    local download_dir
    if [[ -n "${LLAMA_CLI:-}" && ! -x "$llama" ]]; then
        printf 'LLAMA_CLI is not executable: %s\n' "$llama" >&2
        return 1
    fi
    if [[ ! -x "$llama" ]]; then
        if [[ "${SHARD_OFFLINE:-0}" == 1 ]]; then
            printf 'Cached llama-cli is missing at %s. Run once with SHARD_OFFLINE unset to install it.\n' "$llama" >&2
            return 1
        fi
        printf 'Downloading the matching llama.cpp build for the MacBook.\n'
        download_dir=$(mktemp -d)
        trap 'rm -rf -- "$download_dir"' EXIT
        curl -fL --retry 2 "https://github.com/unslothai/llama.cpp/releases/download/$tag/$mac_archive" \
            -o "$download_dir/$mac_archive"
        printf '%s  %s\n' "$mac_hash" "$download_dir/$mac_archive" | shasum -a 256 -c -
        mkdir -p "$HOME/shard"
        tar -xzf "$download_dir/$mac_archive" -C "$HOME/shard"
    fi
    if [[ ! -x "$llama" ]]; then
        printf 'The Mac llama.cpp bundle did not provide an executable at %s.\n' "$llama" >&2
        return 1
    fi

    local inference_args=(--rpc "$workers" --split-mode layer)
    if [[ "${SHARD_OFFLINE:-0}" == 1 ]]; then
        inference_args+=(--offline)
    fi
    if [[ "$model" == nemotron ]]; then
        "$llama" "${inference_args[@]}" --device "MTL0,$devices" \
            --fit on --fit-target "$fit_target" --no-kv-offload -c 256 -b 16 -ub 16 \
            -hf bartowski/nvidia_Llama-3_1-Nemotron-Ultra-253B-v1-GGUF:IQ1_S \
            --single-turn --show-timings -lv 4 -n 16 -sys 'detailed thinking off' \
            -p 'What is 2 + 2? Answer in one sentence.' </dev/null
    else
        "$llama" --rpc "$workers" --list-devices
        "$llama" "${inference_args[@]}" --device "$devices" \
            -hf ggml-org/gemma-3-1b-it-GGUF:Q4_K_M --tensor-split "$split" \
            -ngl 99 -c 512 -n 24 --single-turn \
            -p 'Reply with exactly these two words: shard online.'
    fi
)

action=${1:-help}
if [[ ! $mac_ip =~ $ipv4_pattern || ! $prefix_length =~ ^([1-9]|[12][0-9]|3[0-2])$ ]]; then
    printf 'Set SHARD_MAC_IP to an IPv4 address and SHARD_PREFIX_LENGTH to a number from 1 to 32.\n' >&2
    exit 2
fi
case "$action" in
    help|-h|--help) usage; exit 0 ;;
    usb)
        [[ $# -eq 2 ]] || { usage >&2; exit 2; }
        if [[ ! -d "$2" || ! -w "$2" ]]; then
            printf 'Choose an existing, writable folder for the Windows setup.\n' >&2
            exit 1
        fi
        prepare_windows_setup "$2/shard-setup"
        printf 'Ready. Open shard-setup on each Windows laptop and double-click its numbered launcher.\n'
        exit
        ;;
    share)
        [[ $# -le 2 ]] || { usage >&2; exit 2; }
        share_setup "${2:-}"
        exit
        ;;
    gemma)
        shift
        [[ $# -gt 0 ]] || set -- 1 2
        ;;
    nemotron)
        shift
        [[ $# -gt 0 ]] || set -- 1 2 3 4 5
        ;;
    check|deploy|start|status|stop) shift ;;
    *) usage >&2; exit 2 ;;
esac

workers=()
if [[ $# -eq 1 && $1 == all ]]; then set -- {1..11}; fi
[[ $# -gt 0 ]] || { usage >&2; exit 2; }
labels=("$@")
seen=,
for label in "${labels[@]}"; do
    ip=$(ip_for "$label") || exit 2
    if [[ "$ip" == "$mac_ip" ]]; then
        printf 'Worker address matches the Mac address: %s\n' "$ip" >&2
        exit 2
    fi
    case "$seen" in
        *",$ip,"*) printf 'Worker %s is listed more than once.\n' "$label" >&2; exit 2 ;;
    esac
    seen+="$ip,"
    workers+=("$ip")
done

if [[ "$action" == gemma || "$action" == nemotron ]]; then
    run_inference "$action" "${workers[@]}"
    exit
fi

if [[ "$action" != status && ! -f "$key" ]]; then
    printf 'Run share or usb on this MacBook to generate its SSH key first.\n' >&2
    exit 1
fi
if ! ifconfig | awk -v ip="$mac_ip" '$1 == "inet" && $2 == ip { found = 1 } END { exit !found }'; then
    printf 'Set the MacBook Ethernet address to %s before contacting the workers.\n' "$mac_ip" >&2
    exit 1
fi
ssh_options=(-i "$key" -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=accept-new
    -o "UserKnownHostsFile=$HOME/.ssh/shard_known_hosts" -o ConnectTimeout=5)

failed=0
case "$action" in
    check)
        for i in "${!workers[@]}"; do
            ip=${workers[i]}
            if ssh -n -b "$mac_ip" "${ssh_options[@]}" "shardworker@$ip" whoami >/dev/null; then
                printf 'Worker %s   %s   ready for deployment\n' "${labels[i]}" "$ip"
            else
                printf 'Worker %s   %s   SSH login failed\n' "${labels[i]}" "$ip" >&2
                failed=1
            fi
        done
        ;;
    deploy)
        fetch_archive
        scp_options=("${ssh_options[@]}" -o "BindAddress=$mac_ip")
        if [[ "${SHARD_LEGACY_SCP:-0}" == 1 ]]; then
            scp_options+=(-O)
        fi
        for i in "${!workers[@]}"; do
            ip=${workers[i]}
            printf '\nWorker %s (%s)\n' "${labels[i]}" "$ip"
            if ! scp "${scp_options[@]}" \
                "$cache/$archive" "$project_dir/Worker-Action.ps1" "shardworker@$ip:" ||
                ! deploy_output=$(remote_action deploy "$ip") ||
                [[ "$deploy_output" != *"DEPLOYED $tag"* ]]; then
                printf '%s\n' "${deploy_output:-}" >&2
                printf 'Deploy failed on worker %s\n' "${labels[i]}" >&2
                failed=1
            else
                printf '%s\n' "$deploy_output"
            fi
        done
        ;;
    start)
        pids=()
        cleanup() {
            if [[ ${#pids[@]} -gt 0 ]]; then kill "${pids[@]}" 2>/dev/null || true; fi
        }
        trap cleanup EXIT
        trap 'exit 130' INT
        trap 'exit 143' TERM
        for ip in "${workers[@]}"; do
            remote_action start "$ip" &
            pids+=("$!")
        done
        for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
        ;;
    status)
        for i in "${!workers[@]}"; do
            ip=${workers[i]}
            if nc -G 2 -z -s "$mac_ip" "$ip" 50052 >/dev/null 2>&1; then
                printf 'Worker %s   %s   listening\n' "${labels[i]}" "$ip"
            else
                printf 'Worker %s   %s   offline\n' "${labels[i]}" "$ip"
                failed=1
            fi
        done
        ;;
    stop)
        for ip in "${workers[@]}"; do remote_action stop "$ip" || failed=1; done
        ;;
esac
exit "$failed"
