# Help with RobotLook

Everyone can work on RobotLook. Fix something, add something, or just send a robot that doesn't look right.

- **A bug or a small fix:** send a pull request right away.
- **Something bigger:** [open an issue](https://github.com/liborvyleta/RobotLook/issues/new/choose) first, so we agree on it before you spend your time.

## Build it

You need Xcode 26 or later. Fork the repository, then:

```sh
git clone https://github.com/YOUR-NAME/RobotLook.git
cd RobotLook
swift test
scripts/build.sh --install
```

The last line replaces the RobotLook in your Applications folder and opens it. After every build, macOS may ask again whether RobotLook can open your Documents folder.

## AI is welcome

Use any AI tool you like. It doesn't count against your change, the main thing is that the work moves on.

- Say in the issue or pull request which tool you used and for what.
- Try the result on your own Mac before you send it.
- The author of a commit is the person who sends it, so leave the tool out of the authors.

## Where to start

- **Robots that don't open or look wrong.** This helps the most. Send a link to the robot, or fix it and add a test.
- **More kinds of meshes.** STL, DAE, OBJ and glTF work. Ogre `.mesh` and `.vtk` don't yet, see `Sources/RobotKit/MeshLoader.swift`.
- **Clearer messages.** The mistakes RobotLook finds in a file are described in `Sources/RobotKit/Findings.swift`.

## Good to know

- RobotLook works without ROS and without other packages, and it should stay that way.
- Robots never leave the Mac, and the Finder preview never goes online.
- Reading and drawing robots belongs in `Sources/RobotKit`, which the app and the Finder preview share. Please add a test. Tests write their small robots right in the code, so no robot files are needed in the repository.
- Send only robots, code and pictures you may share, nothing that belongs to your employer. Your change will be released under the [MIT License](../LICENSE).
- Please keep to the [code of conduct](CODE_OF_CONDUCT.md).
