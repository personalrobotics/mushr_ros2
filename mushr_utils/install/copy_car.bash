#!/usr/bin/env bash
# Run on a workstation with SSH access to the MuSHR cars.
set -euo pipefail

usage() {
    cat <<'HELP'
Usage: copy_car.bash [--apply] [--with-container] [--domain ID] SOURCE TARGET [TARGET ...]
Use hostnames or user@host. The default SSH user is mushr.
Without --apply, check the cars and preview changes without installing.
--with-container  Also copy the stopped source mushr_jazzy container's
                  installed packages and writable layer. Use only with
                  trusted cars and check the source for private data first.

--domain ID       Set the assigned ROS domain for one target car.
                  Required with --with-container on a fresh Jetson.

Requires rsync, SSH, Docker Compose and the NVIDIA container runtime.
The source needs a Jazzy car workspace in ~/colcon_ws. Exit mushr_jazzy
on each target before applying. The script backs up the old workspace and
preserves matching target calibration and DDS files. See COPY_CAR.md.
HELP
}

apply=false
copy_container=false
new_domain=
while (($#)); do
    case "$1" in
        --apply) apply=true ;;
        --with-container) copy_container=true ;;
        --domain)
            if [[ ! ${2:-} =~ ^[0-9]{1,3}$ ]] || ((10#$2 > 232)); then
                echo "Expected a ROS domain ID between 0 and 232." >&2
                exit 2
            fi
            new_domain=$((10#$2))
            shift
            ;;
        -h|--help) usage; exit 0 ;;
        -*) usage >&2; exit 2 ;;
        *) break ;;
    esac
    shift
done
if (($# < 2)); then
    usage >&2
    exit 2
fi

if [[ -n $new_domain ]] && { ! $copy_container || (($# != 2)); }; then
    echo "Use --domain with --with-container and one target." >&2
    exit 2
fi

cars=()
for car in "$@"; do
    [[ $car == *@* ]] || car="mushr@$car"
    if [[ ! $car =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*@[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]]; then
        echo "Invalid SSH destination: $car" >&2
        exit 2
    fi
    cars+=("$car")
done
source_car=${cars[0]}
targets=("${cars[@]:1}")
work=$(mktemp -d /tmp/mushr-copy.XXXXXXXX)
run_id=$(date -u +%Y%m%dT%H%M%SZ)-${work##*.}
image="mushr-copy:${run_id,,}"
ssh_options=(-o ConnectTimeout=10 -o ControlMaster=auto -o ControlPersist=60
             -o "ControlPath=$work/%C")
sync=(rsync -a --no-owner --no-group --safe-links -e "ssh ${ssh_options[*]}")
source_image=false
umask 077

remote() {
    ssh "${ssh_options[@]}" "$@"
}

cleanup() {
    if $source_image; then
        remote "$source_car" "docker image rm '$image'" >/dev/null || true
    fi
    for car in "${cars[@]}"; do
        ssh "${ssh_options[@]}" -O exit "$car" 2>/dev/null || true
    done
    rm -rf -- "$work"
}
trap cleanup EXIT

# Use the host machine ID to catch aliases for the same car.
declare -A seen=() launchers=() domains=()
fresh_target=false
for car in "${cars[@]}"; do
    echo "Checking $car"
    info=$(remote "$car" 'set -e
        test ! -L "$HOME/colcon_ws"
        command -v rsync >/dev/null
        docker compose version >/dev/null
        docker info --format "{{json .Runtimes}}" | grep -q nvidia
        test -x /usr/bin/tegrastats
        if docker container inspect mushr_jazzy >/dev/null 2>&1; then
            test -d "$HOME/colcon_ws/src"
            docker inspect -f "{{.State.Status}}" mushr_jazzy
            docker inspect -f "{{range .Config.Env}}{{println .}}{{end}}" mushr_jazzy | grep -Fxq ROS_DISTRO=jazzy
            docker inspect -f "{{range .Mounts}}{{println .Destination .Source}}{{end}}" mushr_jazzy |
                grep -Fxq "/root/colcon_ws $HOME/colcon_ws"
            # The installer sets the domain in .bashrc, which can override Docker ENV.
            domain=$(docker cp mushr_jazzy:/root/.bashrc - | tar -xO |
                sed -nE "s/^[[:space:]]*export ROS_DOMAIN_ID=([0-9]+)[[:space:]]*$/\1/p" | tail -n 1)
            if test -z "$domain"; then
                domain=$(docker inspect -f "{{range .Config.Env}}{{println .}}{{end}}" mushr_jazzy |
                    sed -n "s/^ROS_DOMAIN_ID=//p")
            fi
            echo "${domain:--}"
        else
            echo missing
            echo -
        fi
        cat /etc/machine-id
        uname -m
        head -n 1 /etc/nv_tegra_release
        launcher=$(command -v mushr_jazzy || true)
        if test -x "$HOME/.local/bin/mushr_jazzy"; then launcher="$HOME/.local/bin/mushr_jazzy"; fi
        if test -n "$launcher"; then readlink -f "$launcher"; else echo -; fi')
    mapfile -t details <<< "$info"
    state=${details[0]}
    domain=${details[1]}
    machine=${details[2]}
    platform="${details[3]} ${details[4]}"
    launcher=${details[5]}
    if [[ -z $machine || -n ${seen[$machine]:-} ]]; then
        echo "Repeated or unidentified car: $car" >&2
        exit 1
    fi
    seen[$machine]=$car
    if [[ $car == "$source_car" ]]; then
        if [[ $state == missing ]]; then
            echo "The source needs a working mushr_jazzy container." >&2
            exit 1
        fi
        source_platform=$platform
        if $copy_container && [[ $state != exited ]]; then
            echo "Exit the source container before copying it." >&2
            exit 1
        fi
    elif [[ $state == missing ]]; then
        if ! $copy_container || [[ -z $new_domain ]]; then
            echo "For a new car use --with-container --domain ID with its assigned domain." >&2
            exit 1
        fi
        fresh_target=true
    elif [[ $state != exited ]]; then
        echo "Exit mushr_jazzy on $car before copying." >&2
        exit 1
    fi
    if $copy_container && [[ $platform != "$source_platform" ]]; then
        echo "Source and $car have different architectures or Jetson releases." >&2
        exit 1
    fi
    if [[ $car != "$source_car" ]]; then
        domain=${new_domain:-$domain}
        if [[ ! $domain =~ ^[0-9]{1,3}$ ]] || ((10#$domain > 232)); then
            echo "Could not determine the ROS domain for $car. Use --with-container --domain ID." >&2
            exit 1
        fi
        echo "$car will use ROS domain $domain"
    fi
    domains[$car]=$domain
    if [[ $launcher == */colcon_ws/src/* ]]; then
        launchers[$car]=${launcher#*/colcon_ws/src/}
    fi
done

# The workspace is a bind mount. Docker commit alone would omit it.
mkdir "$work/src"
echo "Reading the source workspace from $source_car"
"${sync[@]}" --info=skip2 --exclude='.git' --exclude='__pycache__' --exclude='*.pyc' \
    --exclude='.ssh' --exclude='.docker' --exclude='.env' --exclude='*.bag' \
    --exclude='*.mcap' --exclude='*.db3' --exclude='*.log' \
    "$source_car:colcon_ws/src/" "$work/src/"
if [[ ! -f "$work/src/mushr478/final/1_car_launch_ros2_session.sh" ||
      ! -f "$work/src/mushr/mushr_utils/install/docker-compose-robot.yml" ]]; then
    echo "Expected the Jazzy robot checkout and final project in src/mushr and src/mushr478." >&2
    exit 1
fi
# A generated launcher may contain the source car's home path and domain.
if [[ -n ${launchers[$source_car]:-} ]]; then
    rm -f -- "$work/src/${launchers[$source_car]}"
fi
if $apply && $copy_container; then
    echo "Saving the source container, including installed dependencies"
    remote "$source_car" "docker commit mushr_jazzy '$image' >/dev/null"
    source_image=true
    remote "$source_car" "docker save '$image'" > "$work/image.tar"
fi

# Keep destination-specific settings, but only for packages in the snapshot.
settings=(
    --include='*/' --include='vesc.yaml' --include='sensors.yaml'
    --include='ydlidar.yaml' --include='*calib*' --include='*camera_info*.yaml' --include='cyclone_dds.xml'
    --exclude='*'
)

install_target() {
    local car=$1 stage=".mushr-stage-$run_id"
    echo "Preparing $car"
    mkdir "$work/$car"
    cp -a "$work/src" "$work/$car/src"
    if $fresh_target; then
        if ! $apply; then
            echo "Preview only. Would install the Jazzy container and both source trees."
            return
        fi
    elif [[ -n ${launchers[$car]:-} ]]; then
        # The installer creates this file locally and links to it from /usr/local/bin.
        local launcher=${launchers[$car]}
        if [[ ! -d "$work/$car/src/${launcher%/*}" ]]; then
            echo "The source is missing the directory for $car's launcher." >&2
            exit 1
        fi
        "${sync[@]}" "$car:colcon_ws/src/$launcher" "$work/$car/src/$launcher"
    fi
    if ! $fresh_target; then
        "${sync[@]}" --existing --checksum "${settings[@]}" \
            "$car:colcon_ws/src/" "$work/$car/src/"
    fi
    if ! $apply; then
        "${sync[@]}" --dry-run --checksum --itemize-changes --delete \
            "$work/$car/src/" "$car:colcon_ws/src/"
        echo "Preview only. A successful build would replace the workspace on $car."
        return
    fi

    remote "$car" "mkdir -m 700 '$stage'"
    "${sync[@]}" "$work/$car/src/" "$car:$stage/src/"
    if $copy_container; then
        remote "$car" "docker load" < "$work/image.tar"
    fi
    remote "$car" "bash -s -- '$stage' '$run_id' '$image' '$copy_container' '${domains[$car]}' '$fresh_target' '$new_domain'" <<'REMOTE'
set -euo pipefail
stage="$HOME/$1"
backup="$HOME/colcon_ws.backup-$2"
image=$3
copy_container=$4
export ROS_DOMAIN_ID=$5
fresh=$6
workspace="$HOME/colcon_ws"
old_container="mushr_jazzy_backup_$2"
new_container="mushr_jazzy_new_$2"
swapped=false
had_workspace=false
renamed=false
candidate=false
installed=false
complete=false

rollback() {
    if [[ -n ${shell_config:-} ]]; then rm -f -- "$shell_config"; fi
    if ! $complete; then
        set +e
        if $installed; then docker rename mushr_jazzy "$new_container"; fi
        if $renamed; then docker rename "$old_container" mushr_jazzy; fi
        if $candidate; then docker rm -f "$new_container" >/dev/null; fi
        if $swapped; then
            if [[ -d $workspace ]]; then mv -T "$workspace" "$stage"; fi
            if $had_workspace; then mv -T "$backup" "$workspace"; fi
        fi
        echo "Install failed. Check $stage and $backup." >&2
    fi
    if ! $copy_container; then docker image rm "$image" >/dev/null || true; fi
}
trap rollback EXIT
check_target() {
    if $fresh; then
        ! docker container inspect mushr_jazzy >/dev/null 2>&1
    else
        test "$(docker inspect -f '{{.State.Status}}' mushr_jazzy)" = exited
    fi
}
check_target
if ! $copy_container; then
    # Include packages installed after the original image was built.
    docker commit mushr_jazzy "$image" >/dev/null
fi
echo "Building the staged workspace"
docker run --rm --runtime=nvidia --network none \
    -v "$stage:/root/colcon_ws" -w /root/colcon_ws "$image" bash -ec '
        source /opt/ros/jazzy/setup.bash
        colcon build --symlink-install --cmake-args -DCMAKE_CXX_STANDARD=17
        source install/setup.bash
        for package in mushr_base mushr_hardware mushr_sim vesc_main ydlidar ydlidar_ros2_driver realsense2_camera cse478 localization planning control; do
            ros2 pkg prefix "$package"
        done
        test -f "$(ros2 pkg prefix --share cse478)/maps/002.yaml"
        python3 -c "import range_libc, numpy, tf_transformations"
    '
check_target
test ! -e "$backup"
if [[ -e "$workspace" ]]; then
    mv -T "$workspace" "$backup"
    had_workspace=true
fi
swapped=true
mv -T "$stage" "$workspace"

if $copy_container; then
    # Reuse the target's robot Compose settings and preserve its DDS setup.
    export MUSHR_INSTALL_PATH="$workspace/src/mushr/mushr_utils/install"
    export MUSHR_WS_PATH="$HOME" MUSHR_REAL_ROBOT=1 MUSHR_OS_TYPE=$(uname -m)
    compose="$MUSHR_INSTALL_PATH/docker-compose-robot.yml"
    test -f "$compose"
    if $fresh; then
        test ! -e "$HOME/.local/bin/mushr_jazzy"
    fi
    candidate=true
    printf 'services:\n  mushr_jazzy:\n    image: %s\n' "$image" |
        docker compose -f "$compose" -f - run --no-deps --pull never \
            --name "$new_container" -d mushr_jazzy bash
    docker stop "$new_container" >/dev/null
    docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$new_container" |
        grep -Fxq "ROS_DOMAIN_ID=$ROS_DOMAIN_ID"
    # Keep target shell settings. The stock Jazzy image hardcodes domain 0
    # and a peer list in .bashrc, so the Compose environment alone is insufficient.
    shell_config=$(mktemp)
    if $fresh; then
        docker cp "$new_container:/root/.bashrc" - | tar -xO > "$shell_config"
    else
        docker cp mushr_jazzy:/root/.bashrc - | tar -xO > "$shell_config"
        docker cp mushr_jazzy:/root/cyclone_dds.xml - | docker cp - "$new_container:/root/"
    fi
    if [[ -n $7 ]]; then
        # An explicit domain can differ from the one in the saved peer file.
        printf '\nunset CYCLONEDDS_URI\nexport ROS_AUTOMATIC_DISCOVERY_RANGE=SUBNET\n' >> "$shell_config"
    fi
    printf '\nexport ROS_DOMAIN_ID=%s\n' "$ROS_DOMAIN_ID" >> "$shell_config"
    printf '%s\n' 'source /root/colcon_ws/install/local_setup.bash' >> "$shell_config"
    docker cp "$shell_config" "$new_container:/root/.bashrc"
    rm -f -- "$shell_config"
    if ! $fresh; then
        docker rename mushr_jazzy "$old_container"
        renamed=true
    fi
    docker rename "$new_container" mushr_jazzy
    installed=true
    if $fresh; then
        mkdir -p "$HOME/.local/bin"
        launcher=$(mktemp "$HOME/.local/bin/mushr_jazzy.XXXXXXXX")
        if [[ -x "$MUSHR_INSTALL_PATH/mushr_jazzy" ]]; then
            printf '#!/bin/bash\nexport ROS_DOMAIN_ID=%q MUSHR_REAL_ROBOT=1 MUSHR_WS_PATH=%q\nexec %q "$@"\n' \
                "$ROS_DOMAIN_ID" "$HOME" "$MUSHR_INSTALL_PATH/mushr_jazzy" > "$launcher"
        else
            # Older Jazzy installs generate a launcher with hard-coded host paths.
            cat > "$launcher" <<'LAUNCHER'
#!/bin/bash
set -e
if [[ $(docker inspect -f '{{.State.Running}}' mushr_jazzy) == false ]]; then
    docker start mushr_jazzy >/dev/null
fi
exec docker exec -it mushr_jazzy bash
LAUNCHER
        fi
        chmod +x "$launcher"
        mv -T "$launcher" "$HOME/.local/bin/mushr_jazzy"
    fi
fi
complete=true
echo "Installed Jazzy on ROS domain $ROS_DOMAIN_ID."
if $had_workspace; then echo "Previous workspace: $backup"; fi
if $renamed; then echo "Previous container: $old_container"; fi
REMOTE
}

for target in "${targets[@]}"; do
    install_target "$target"
done
