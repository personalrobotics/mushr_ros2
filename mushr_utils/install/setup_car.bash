#!/usr/bin/env bash
# Set up a fresh MuSHR car through step 3 of COPY_CAR.md.
set -euo pipefail

usage() {
    cat <<'HELP'
Usage: ./setup_car.bash [DOCKER_HUB_OWNER] [ROS_DOMAIN_ID]
Run as the car's normal user on a JetPack 7 Jetson with internet access.
The script prompts for missing arguments and uses sudo for host setup.
It pulls OWNER/mushr-jazzy:robot and clones the robot and course repos over
SSH. Register the Jetson's SSH public key with GitHub and UW GitLab first.
Your GitLab account needs access to the staff repository.
HELP
}

if [[ ${1:-} == --help || ${1:-} == -h ]]; then
    usage
    exit 0
fi
if (($# > 2)); then
    usage >&2
    exit 2
fi

owner=${1:-}
domain=${2:-}
if [[ -z $owner ]]; then read -r -p 'Docker Hub repository owner: ' owner; fi
if [[ -z $domain ]]; then read -r -p 'Assigned ROS domain: ' domain; fi
if [[ ! $owner =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
    echo "Enter just the Docker Hub username or organization." >&2
    exit 2
fi
if [[ ! $domain =~ ^[0-9]{1,3}$ ]] || ((10#$domain > 232)); then
    echo "Enter the assigned ROS domain as a number from 0 to 232." >&2
    exit 2
fi
domain=$((10#$domain))
if [[ $(uname -m) != aarch64 || ! -r /etc/nv_tegra_release || ! -x /usr/bin/tegrastats ]]; then
    echo "Run this on a Jetson with JetPack installed, including tegrastats." >&2
    exit 1
fi
if ((EUID == 0)); then
    echo "Run as the car's normal user. The script calls sudo when needed." >&2
    exit 1
fi

workspace="$HOME/colcon_ws"
image="$owner/mushr-jazzy:robot"
staff_url=${MUSHR_STAFF_URL:-git@gitlab.cs.washington.edu:cse478/staff/mushr478-ros2-staff.git}
export MUSHR_WS_PATH="$HOME" MUSHR_REAL_ROBOT=1

echo "Installing host tools"
sudo apt-get update
sudo apt-get install -y git vcstool ca-certificates curl
if ! command -v nvidia-ctk >/dev/null; then
    sudo apt-get install -y nvidia-container
fi
if ! command -v docker >/dev/null; then
    # Use Docker's Ubuntu repository for the engine and Compose plugin.
    sudo install -d -m 0755 /etc/apt/keyrings
    sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
    sudo chmod a+r /etc/apt/keyrings/docker.asc
    sudo tee /etc/apt/sources.list.d/docker.sources >/dev/null <<'APT'
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: noble
Components: stable
Architectures: arm64
Signed-By: /etc/apt/keyrings/docker.asc
APT
    sudo apt-get update
    sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
elif ! docker compose version >/dev/null 2>&1; then
    sudo apt-get install -y docker-compose-plugin || sudo apt-get install -y docker-compose-v2
fi
sudo systemctl enable --now docker
docker_cmd=(docker)
if ! docker info >/dev/null 2>&1; then
    docker_cmd=(sudo docker)
fi
if [[ $("${docker_cmd[@]}" info --format '{{json .Runtimes}}') != *'"nvidia"'* ]]; then
    sudo nvidia-ctk runtime configure --runtime=docker
    sudo systemctl restart docker
fi

if "${docker_cmd[@]}" container inspect mushr_jazzy >/dev/null 2>&1; then
    if [[ $("${docker_cmd[@]}" inspect -f '{{index .Config.Labels "mushr.setup"}}' mushr_jazzy) != "$image" ]]; then
        echo "An existing mushr_jazzy container belongs to another setup. Move it aside before retrying." >&2
        exit 1
    fi
    reuse_container=true
else
    reuse_container=false
fi

echo "Pulling $image"
"${docker_cmd[@]}" pull "$image"
"${docker_cmd[@]}" tag "$image" mushr-jazzy:robot

# A retry can reuse a completed checkout without overwriting local work.
checkout() {
    local url=$1 branch=$2 directory=$3 origin
    if [[ ! -e $directory ]]; then
        git clone --branch "$branch" --single-branch "$url" "$directory"
        return
    fi
    # Accept a checkout made with the earlier HTTPS instructions.
    origin=$(git -C "$directory" remote get-url origin)
    if [[ $origin == https://*/* ]]; then
        origin=${origin#https://}
        origin="git@${origin%%/*}:${origin#*/}"
    fi
    if [[ ${origin%.git} != "${url%.git}" ||
          $(git -C "$directory" branch --show-current) != "$branch" ]]; then
        echo "Expected $directory to contain $url on branch $branch." >&2
        exit 1
    fi
}

echo "Cloning the robot and course repositories"
mkdir -p "$workspace/src"
cd "$workspace/src"
checkout git@github.com:tan7271/mushr_ros2.git mushr-jazzy mushr
vcs import --skip-existing < mushr/base-repos.yaml
checkout "$staff_url" IL-assignment mushr478

echo "Installing VESC and LiDAR device rules"
rules="$workspace/src/mushr/mushr_utils/udev_rules"
for rule in 99-vesc.rules ydlidar.rules ydlidar-2303.rules; do
    if [[ ! -e /etc/udev/rules.d/$rule ]]; then
        sudo install -m 0644 "$rules/$rule" /etc/udev/rules.d/
    fi
done
sudo udevadm control --reload-rules
sudo udevadm trigger --subsystem-match=tty
echo "Connect the VESC, LiDAR and camera, and pair the controller on the Jetson."

cd "$workspace/src/mushr/mushr_utils/install"
if $reuse_container; then
    "${docker_cmd[@]}" start mushr_jazzy >/dev/null
else
    # sudo normally strips the variables used by the Compose bind mount.
    compose=("${docker_cmd[@]}" compose)
    if [[ ${docker_cmd[0]} == sudo ]]; then
        compose=(sudo env "MUSHR_WS_PATH=$HOME" MUSHR_REAL_ROBOT=1 docker compose)
    fi
    "${compose[@]}" -f docker-compose-robot.yml run --no-deps --pull never \
        --label "mushr.setup=$image" --name mushr_jazzy -d mushr_jazzy bash
fi

echo "Building the Jazzy workspace"
"${docker_cmd[@]}" exec -i mushr_jazzy bash -se -- "$domain" <<'BUILD'
cd /root/colcon_ws
source /opt/ros/jazzy/setup.bash
colcon build --symlink-install --cmake-args -DCMAKE_CXX_STANDARD=17
source install/local_setup.bash
ros2 pkg prefix planning >/dev/null
ros2 pkg prefix mushr_base >/dev/null

# Load these settings after the image's default domain and DDS peer file.
cat > /root/.mushr-car.bash <<EOF
export ROS_DOMAIN_ID=$1
unset CYCLONEDDS_URI
export ROS_AUTOMATIC_DISCOVERY_RANGE=SUBNET
source /root/colcon_ws/install/local_setup.bash
EOF
if ! grep -Fxq 'source /root/.mushr-car.bash' /root/.bashrc; then
    printf '\nsource /root/.mushr-car.bash\n' >> /root/.bashrc
fi
BUILD

echo "Setup complete. Open a Jazzy shell for step 4 with:"
echo "${docker_cmd[*]} exec -it mushr_jazzy bash"
