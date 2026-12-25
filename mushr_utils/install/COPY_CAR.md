# Copy a MuSHR Jazzy car and run the final project

## 1. Copy the car

Stop the launch session and exit `mushr_jazzy` on the source car. From this
directory on the workstation, download its workspace and container into a
**new** local folder. Use a hostname or `user@hostname` for each car.

```bash
read -r -p 'Source car: ' source_car
./copy_car.bash download "$source_car" ~/car-backup
```

Keep `src/`, `image.tar`, and `source-info` together in `~/car-backup`. The
source car can now go offline. For a fresh target, set up JetPack, SSH,
rsync, Docker Compose, the NVIDIA runtime, and the
[VESC and LiDAR device rules](../udev_rules/). If the target already runs
Jazzy, exit its container first.

Upload from the workstation using the **target car's** assigned ROS domain.

```bash
read -r -p 'Target car: ' target_car
read -r -p 'Target ROS domain: ' domain
./copy_car.bash upload --apply --domain "$domain" ~/car-backup "$target_car"
```

The script rebuilds the workspace on the target and backs up any previous
workspace. Repeat only the upload for each new car. Omit `--apply` to preview.

## 2. Start the new car

Connect the VESC, LiDAR, and camera, then pair the controller. On the car,
run `~/.local/bin/mushr_jazzy` for a fresh copy or `mushr_jazzy` for an existing
installation. Use the target car's VESC calibration. With the wheels raised,
test steering and stopping inside the container.

```bash
source ~/colcon_ws/install/setup.bash
ros2 launch mushr_base teleop.launch.py
```

Stop teleop with Ctrl+C. Set `num_goals` in the launcher to match the assigned
waypoints in `planning/config/final_proj_waypoints.yaml`, then start the final.

```bash
cd ~/colcon_ws/src/mushr478/final
./1_car_launch_ros2_session.sh
```

## 3. Run the route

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
