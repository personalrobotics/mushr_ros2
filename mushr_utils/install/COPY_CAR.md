# Copy a MuSHR Jazzy car and verify the final project

Run [copy_car.bash](copy_car.bash) from a workstation with SSH access to the cars.
It copies the working source tree from `~/colcon_ws/src`, builds it on each
target, and checks the ROS packages, room 002 map, and Python imports before
switching workspaces. It never starts teleop or sends a goal.

## Before copying

- Use a working Jazzy car with a `mushr_jazzy` container, the robot checkout at
  `~/colcon_ws/src/mushr`, and your final project at `~/colcon_ws/src/mushr478`.
  Save edits and stop the launch session. Exit the source container if copying it.
- On each target, stop any running robot sessions and exit `mushr_jazzy`. A fresh
  Jetson needs JetPack, SSH, rsync, Docker Engine, Compose v2, the NVIDIA runtime,
  and access to Docker as the SSH user. Check the VESC and LiDAR rules separately.
- For a container transfer, use matching Jetson Linux releases and CPU
  architectures. Allow space for the image on the workstation and for the image,
  new build, and backup on the target. Review the source container for personal
  files and credentials because the transfer includes its writable layer.
- Use each car's assigned hostname and domain. The script defaults to the
  `mushr` SSH user. Specify `user@hostname` if the car uses another account.

On each car, check the host setup over SSH.

```bash
head -n 1 /etc/nv_tegra_release
uname -m
docker compose version
docker info --format '{{json .Runtimes}}'
docker ps -a --filter name=mushr_jazzy
df -h "$HOME"
```

The runtime list should include `nvidia`. If the target has no network connection,
establish one before copying. A USB network link can work for one car at a time.
Check that the workstation can reach each car by its own address.

## Preview and copy

From this directory on the workstation, enter the actual hostnames and the
target's assigned ROS domain. Preview first. Only the command with `--apply`
installs the copy.

```bash
read -r -p 'Source car: ' source_car
read -r -p 'Target car: ' target_car
read -r -p 'Target ROS domain: ' domain
./copy_car.bash --with-container --domain "$domain" "$source_car" "$target_car"
```

For a new car, or to replace a car's container with the working source
container, run the following after checking the preview.

```bash
./copy_car.bash --apply --with-container --domain "$domain" "$source_car" "$target_car"
```

For cars that already have working Jazzy containers, omit `--with-container`
and `--domain` to rebuild just the workspace using each car's own environment.
You can list multiple targets in this mode.

```bash
./copy_car.bash "$source_car" "$target_car"
./copy_car.bash --apply "$source_car" "$target_car"
```

The script skips Git metadata, common logs, bag files, and unsafe symlinks.
Keep the original repository for committing and pushing changes. Existing
target settings such as `vesc.yaml`, `ydlidar.yaml`, `sensors.yaml`, and
`cyclone_dds.xml` are retained where the relative paths match. A new car may
inherit the source calibration. Check it before driving.

## After copying

### 1. Check the hardware on the Jetson host

With the wheels clear of the floor, connect the VESC, LiDAR, camera, and
controller. Check the device links and USB IDs.

```bash
ls -l /dev/vesc /dev/ydlidar
lsusb
ls -l /dev/input/by-id/
```

If a serial link is missing, check the existing rules in `/etc/udev/rules.d`.
The [device rules](../udev_rules/) include `99-vesc.rules` for USB ID
`0483:5740`, `ydlidar.rules` for `10c4:ea60`, and `ydlidar-2303.rules` for
`067b:2303`. Install only the missing rules matching the connected devices.
For example, for a missing LiDAR rule and a `10c4:ea60` adapter, run:

```bash
cd ~/colcon_ws/src/mushr/mushr_utils/udev_rules
sudo install -m 644 ydlidar.rules /etc/udev/rules.d/ydlidar.rules
sudo udevadm control --reload-rules
sudo udevadm trigger --subsystem-match=tty
```

Check the target's steering center, steering direction, and speed conversion
against its known calibration. The particle filter uses the VESC gains too.

### 2. Check the Jazzy environment

On the target, run `mushr_jazzy` or, for a freshly copied car,
`~/.local/bin/mushr_jazzy`. Inside the container run:

```bash
source ~/colcon_ws/install/setup.bash
printenv ROS_DISTRO ROS_DOMAIN_ID RMW_IMPLEMENTATION
ros2 pkg prefix mushr_base
ros2 pkg prefix planning
test -r "$(ros2 pkg prefix --share cse478)/maps/002.yaml"
```

Expect `jazzy` and the target's assigned domain. For a workspace-only copy,
source the setup file in each new shell. Before starting tmux, ensure that
its new windows also load the workspace. In a new shell, check that
`ros2 pkg prefix planning` works. If needed, add the following once to the
container's `~/.bashrc`.

```bash
source /root/colcon_ws/install/local_setup.bash
```

### 3. Test the car and workstation together

Start a stationary test inside the container.

```bash
ros2 launch mushr_base teleop.launch.py
```

On the workstation, open a Jazzy shell with the planning package installed.
Set the same domain as the car and allow discovery on the local network.

```bash
read -r -p 'Car ROS domain: ' ROS_DOMAIN_ID
export ROS_DOMAIN_ID ROS_AUTOMATIC_DISCOVERY_RANGE=SUBNET
ros2 topic list
ros2 topic hz /car/scan
```

If topics only appear on the car, check the domain and network on both
machines. An explicit `--domain` selects subnet discovery so the old peer
file cannot override the assigned domain. For an existing car using
`CYCLONEDDS_URI`, check the configured domain and peer addresses, especially
if the workstation changed. Confirm the controller publishes on
`/car/teleop/joy` and the VESC reports feedback. With the wheels clear,
test manual control with the left bumper and verify that releasing it stops
the car. Stop this test with Ctrl+C before launching the final session.

### 4. Run the final project

Check the route before sending it. The course launcher may specify
`num_goals:=8` while the waypoint file contains nine poses. Confirm the
assigned route and make the number of published goals match the planner.
The planner starts when the configured count is reached.

```bash
cd ~/colcon_ws/src/mushr478
grep -n num_goals final/1_car_launch_ros2_session.sh
python3 -c 'import yaml; print(len(yaml.safe_load(open("planning/config/final_proj_waypoints.yaml"))["waypoints"]))'
cd final
./1_car_launch_ros2_session.sh
```

On the workstation, start RViz in the same Jazzy environment and domain.

```bash
rviz2 -d "$(ros2 pkg prefix --share planning)/config/planning.rviz"
```

Place the car at the marked start in room 002. Use **2D Pose Estimate**,
check that the laser scan lines up with the walls, and wait for the roadmap
to finish. Check the map and controller from a second car terminal.

```bash
ros2 lifecycle get /map_server
ros2 run tf2_ros tf2_echo map car/base_footprint
ros2 service list | grep /car/controller/follow_path
```

Start recording the required topics before publishing the goals. Use a new
bag directory for each run.

```bash
cd ~/colcon_ws
ros2 bag record -o "final-$(date +%Y%m%d-%H%M%S)" /map /car/scan \
  /car/particle_filter/inferred_pose /car/particle_filter/particles /tf \
  /car/controller/path/poses /car/controller/real_path/poses \
  /move_base_simple/goal /car/teleop/joy /tf_static /initialpose
```

In a separate sourced car terminal, run the publisher from its own directory
because it reads the configuration using a relative path.

```bash
cd ~/colcon_ws/src/mushr478/planning/src/planning
python3 multi_goal_pub.py
```

Check the plotted path before holding the right bumper for autonomous control.
Release it to stop. Keep the backup until the car passes a full run.

## Restore an existing car

If a build fails before the switch, the original workspace remains in place.
After a successful switch, the script prints the backup paths. To restore,
stop the launch session and exit the container. Move the new workspace aside,
then move the printed `colcon_ws.backup-...` directory back to `~/colcon_ws`.
If the script also printed a previous container name, rename the current
container aside and rename the backup to `mushr_jazzy`. Keep the workspace and
container from the same copy together.
