---
description: Capture the screen and look at it
argument-hint: "[screen|window|area|output <name>] [-s 0.5] [-d 3]"
allowed-tools: Bash(shot *), Read
---

A screenshot was captured at this path: !`shot $ARGUMENTS`

Read that path with the Read tool, then answer the user about what is on the
screen. If they gave no further instruction, describe what the screen shows and
stop. Do not capture a second screenshot unless they ask for one.
