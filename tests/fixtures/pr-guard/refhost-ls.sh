#!/bin/bash
# The QE skill's scripts run osc against SUSE's OBS: trusted only as merged.
osc -A https://api.suse.de ls "$@"
