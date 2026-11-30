#!/bin/zsh

[[ -o interactive && $SHLVL -le 1 && ( -v aliases[cal] || -v commands[cal] ) ]] && {
  echo
  cal
  echo
}
