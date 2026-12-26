<div align="center">

<img src="docs/icon.png" width="120" alt="">

# RobotLook

**Look at a robot by pressing the space bar.**

A free, open-source viewer of URDF and xacro robot models for macOS. No ROS needed.

[![Release](https://img.shields.io/github/v/release/liborvyleta/RobotLook?color=0a48a6)](https://github.com/liborvyleta/RobotLook/releases/latest)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-0a48a6)
[![MIT License](https://img.shields.io/badge/license-MIT-0a48a6)](LICENSE)

### [Download for Mac](https://github.com/liborvyleta/RobotLook/releases/latest/download/RobotLook.dmg)

<a href="docs/intro.mp4"><img src="docs/intro.webp" width="860" alt="Pressing space on a robot file in Finder shows the robot. In the RobotLook window its joints move with sliders and by dragging, parts that collide turn red, a click shows the mass of a part, a template gets a gripper from its settings, and a mistake disappears when the file is fixed"></a>

<sub><a href="docs/intro.mp4">Watch with sound</a></sub>

</div>

## What it does

- **Previews in Finder.** Select a `.urdf` or `.xacro` file and press space. The robot is there, with all its parts, and you can turn it around.
- **Opens xacro without ROS.** Templates are filled in on your Mac. When one describes several robots, RobotLook asks which one you want, and its settings are there to change.
- **Moves every joint.** Use a slider, type an exact number, click a part of the robot and drag it, or let all joints swing at once.
- **Shows collisions.** Move the robot and parts that run into each other turn red, with their names below.
- **Finds mistakes.** Missing meshes, joints without limits, links that hang in the air, meshes in millimeters, and masses or inertias that no real object can have.
- **Shows what is inside.** Collision shapes, the axes of each link, centers of mass and inertia. Click a part to see its mass, joint and file.
- **Follows your work.** Save the file in your editor and the robot changes at once, in the same pose. If you save it half-finished, the last good robot stays.
- **Gives it on.** Save a picture for your paper or slides, also without a background, or export a template as plain URDF.

<div align="center">
<img src="docs/window.webp" width="860" alt="The RobotLook window with a Unitree G1. The torso is selected, a card shows its mass, joint and file, yellow dots mark the center of mass of each part">
</div>

## Install

1. Download [RobotLook.dmg](https://github.com/liborvyleta/RobotLook/releases/latest/download/RobotLook.dmg), open it and drag RobotLook onto Applications.
2. Open RobotLook. macOS will say it can't verify the app, because it isn't notarized by Apple.
3. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.

Opening it once also turns on the preview in Finder. RobotLook needs macOS 14 or later and works on Apple silicon and Intel.

No robot at hand? Try the [Franka arms](https://github.com/frankarobotics/franka_description), the [Unitree robots](https://github.com/unitreerobotics/unitree_ros) or the [SO-101](https://github.com/TheRobotStudio/SO-ARM100). Download the whole repository, because a URDF file only names its meshes.

<div align="center">
<img src="docs/robots.webp" width="860" alt="A Franka arm, a waving Unitree G1 humanoid, a Unitree Go2 and a small SO-101 arm on a blue background, drawn by RobotLook">
</div>

## Build from source

With Xcode 26 or later:

```sh
git clone https://github.com/liborvyleta/RobotLook.git
cd RobotLook
scripts/build.sh --install
```

`swift test` runs the tests.

## Good to know

- Meshes can be STL, DAE, OBJ or glTF. SDF and MJCF robots aren't supported.
- glTF files should have Y up, and RobotLook stands them up as Drake and the latest RViz do. If a robot only fits together the other way, it leaves them as they are and says so.
- The xacro reader is written from scratch. Compared with the original on 2,012 files from 100 public repositories, it gives the same result for all 1,783 files that the original can open.
- RobotLook shows robots, it doesn't simulate them. There is no gravity, and parts that collide turn red but don't stop.
- Collisions use the collision shapes from the file, triangle by triangle. Parts joined by a joint and parts that overlap already at rest are left out. In 1,200 random poses of four robots, 1,198 gave the same colliding parts as [FCL](https://github.com/flexible-collision-library/fcl).
- The Finder preview may read files in other folders, because that is where the meshes are. macOS asks before it opens your Documents folder, and the preview waits for your answer.
- Your robots never leave your Mac. Once a day, while it is open, RobotLook asks GitHub for the number of the newest version and tells you when there is one. You can turn that off in the RobotLook menu. The Finder preview never goes online.

## Work on it with me

Send a fix, an idea or a robot that doesn't open. It's fine to use AI. [Here is how to start](.github/CONTRIBUTING.md).

Something doesn't look right? [Open an issue](https://github.com/liborvyleta/RobotLook/issues) and attach the robot, or a link to it.

---

Made by [Libor Výleta](https://www.linkedin.com/in/libor-vyleta/) · [MIT License](LICENSE)

<sub>The robots in the pictures belong to their makers and aren't part of RobotLook, which has no connection to them: FR3 by Franka Robotics (Apache 2.0), G1 and Go2 by Unitree Robotics (BSD 3-Clause), SO-101 by The Robot Studio (Apache 2.0).</sub>
