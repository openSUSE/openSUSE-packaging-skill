#!/bin/bash
# Duplicates descriptors only: a dynamic one, quoted and not, and a numbered one.
exec {diefd}>&2
echo "note" >&"$diefd"
echo "note" >&$diefd
echo "note" >&${diefd}
echo "note" >&2
