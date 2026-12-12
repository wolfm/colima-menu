# Colima Menu

A macOS menu bar app that shows Colima's status, starts and stops it, and lists running containers and Kubernetes pods, and shows the VM's energy use.

![Colima Menu](screenshot.png)

## Install

```
brew tap wolfm/colima-menu https://github.com/wolfm/colima-menu.git
brew trust wolfm/colima-menu
brew install colima-menu
brew services start colima-menu
```

Update with `brew upgrade colima-menu`.

## Release

Set the new tag in `Formula/colima-menu.rb`, commit, then tag that commit and push the tag.

## Credits

The llama icon comes from the [Colima logo](https://github.com/abiosoft/colima) (MIT).
