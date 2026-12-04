#!/bin/bash

shopt -s nullglob dotglob
for template in ./*.tftpl; do
  [ -f "$template" ] || continue
  mv "$template" "${template%.tftpl}.tf" || exit
done
