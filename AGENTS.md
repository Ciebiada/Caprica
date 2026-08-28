This is a note taking iOS app that stores the notes as plain text  in Org Mode format

The goal is to keep it minimal and focused:
- Support basic Org Mode
  - Focus on outlining and Tasks
- Show agenda
- Sync via iCloud
- UI should be as stock as possible, following Apple's conventions

The plan is to make the app configurable. It will be configurable through a custom `#+BEGIN_SRC` JS block in the `init.org` file. So some of the features should be gated behind config flags

## iOS Simulator
- Don't open the simulator until explicitly asked
