# Set up a MuSHR Jazzy car from Docker Hub

To automate steps 1–3, save [setup_car.bash](setup_car.bash) on the new
Jetson and run `bash setup_car.bash` as the car's normal user. Enter the
Docker Hub owner and the car's assigned ROS domain. Connect the sensors
and pair the controller, then use the command printed by the script to
open a Jazzy shell for step 4.

## 1. Pull the image on the new Jetson

Register the Jetson's SSH public key with GitHub and UW GitLab. The GitLab
account needs access to the staff repository.

Set up JetPack, Docker Engine, Compose v2, and the NVIDIA
container runtime. Connect the Jetson to the internet over Ethernet or Wi-Fi.

On the **Jetson host**, pull the public image without signing in. Enter the
repository owner's Docker Hub username when prompted.

```bash
read -r -p 'Docker Hub repository owner: ' hub_user
image="$hub_user/mushr-jazzy:robot"
docker pull "$image" && docker tag "$image" mushr-jazzy:robot
```

## 2. Clone MuSHR and the course code on the Jetson

On the **Jetson host**, clone the [mushr-jazzy branch](https://github.com/tan7271/mushr_ros2/tree/mushr-jazzy)
into a fresh workspace. Run `vcs import` from `src` so the dependencies in
[base-repos.yaml](../../base-repos.yaml) land in the paths MuSHR expects.

```bash
sudo apt update
sudo apt install -y git vcstool
mkdir -p ~/colcon_ws/src
cd ~/colcon_ws/src
git clone --branch mushr-jazzy --single-branch git@github.com:tan7271/mushr_ros2.git mushr
vcs import < mushr/base-repos.yaml
```

From the same `~/colcon_ws/src` directory, clone the staff repository's
[IL-assignment branch](https://gitlab.cs.washington.edu/cse478/staff/mushr478-ros2-staff/-/tree/IL-assignment).
It includes the final project and the imitation learning assignment.
Use a GitLab account with access to the staff repository.

```bash
git clone --branch IL-assignment --single-branch \
  git@gitlab.cs.washington.edu:cse478/staff/mushr478-ros2-staff.git mushr478
```

## 3. Start the container and build

On the **new Jetson**, set up the [VESC and LiDAR rules](../udev_rules/)
for its hardware. Connect the sensors and pair the controller. Start the
container from the pulled image.

```bash
cd ~/colcon_ws/src/mushr/mushr_utils/install
export MUSHR_WS_PATH="$HOME" MUSHR_REAL_ROBOT=1
docker compose -f docker-compose-robot.yml run --no-deps --pull never \
  --name mushr_jazzy mushr_jazzy bash
```

Inside the **container**, build the workspace.

```bash
cd ~/colcon_ws
source /opt/ros/jazzy/setup.bash
colcon build --symlink-install --cmake-args -DCMAKE_CXX_STANDARD=17
```

After the build succeeds, save the new car's assigned ROS domain and load
the workspace automatically in future shells and tmux windows.

```bash
read -r -p 'Assigned ROS domain: ' domain
printf '\nexport ROS_DOMAIN_ID=%q\n' "$domain" >> ~/.bashrc
cat >> ~/.bashrc <<'EOF'
unset CYCLONEDDS_URI
export ROS_AUTOMATIC_DISCOVERY_RANGE=SUBNET
source /root/colcon_ws/install/local_setup.bash
EOF
source ~/.bashrc
```

To open another shell, run `docker exec -it mushr_jazzy bash` on the Jetson.
If the container stopped, run `docker start mushr_jazzy` first.

## 4. Run the final project

Use the target car's VESC calibration. With the wheels raised, test steering
and stopping with `ros2 launch mushr_base teleop.launch.py`. Stop teleop with
Ctrl+C. Match `num_goals` in the launcher to the assigned waypoints in
`planning/config/final_proj_waypoints.yaml`, then start the final.

```bash
cd ~/colcon_ws/src/mushr478/final
./1_car_launch_ros2_session.sh
```

In a Jazzy shell on the workstation, use the same domain as the car.

```bash
read -r -p 'Car ROS domain: ' ROS_DOMAIN_ID
export ROS_DOMAIN_ID ROS_AUTOMATIC_DISCOVERY_RANGE=SUBNET
rviz2 -d "$(ros2 pkg prefix --share planning)/config/planning.rviz"
```

Place the car at the marked start in room 002. Use **2D Pose Estimate** in RViz
and wait for the roadmap to finish. Start the bag recording in a separate car
terminal before sending waypoints.

```bash
cd ~/colcon_ws
ros2 bag record -o "final-$(date +%Y%m%d-%H%M%S)" /map /car/scan \
  /car/particle_filter/inferred_pose /car/particle_filter/particles /tf \
  /car/controller/path/poses /car/controller/real_path/poses \
  /move_base_simple/goal /car/teleop/joy /tf_static /initialpose
```

In another car terminal inside Jazzy, publish the route.

```bash
cd ~/colcon_ws/src/mushr478/planning/src/planning
python3 multi_goal_pub.py
```

Once the path appears in RViz, hold the **right bumper** to drive autonomously.
Release it to stop.
