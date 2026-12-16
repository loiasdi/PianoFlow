#!/bin/bash
set -eu
base="$(cd "$(dirname "$0")" && pwd)"
cd "$base"
unset PYTHONPATH PYTHONUSERBASE PYTHONSTARTUP PYTHONEXECUTABLE __PYVENV_LAUNCHER__
export PYTHONHOME="$base/runtime" PYTHONUTF8=1 PYTHONNOUSERSITE=1 PYTHONDONTWRITEBYTECODE=1 OPENBLAS_NUM_THREADS=1 VECLIB_MAXIMUM_THREADS=2 OMP_NUM_THREADS=2
export PATH="$base/runtime/bin:/usr/bin:/bin"
exec "$PYTHONHOME/bin/python3" -B -s -S -u -c 'import sys,os,runpy;sys.path[:]=[os.getcwd(),os.environ["PYTHONHOME"]+"/lib/python3.10/site-packages"]+[p for p in sys.path if p.startswith(os.environ["PYTHONHOME"]+"/")];runpy.run_path("main.py",run_name="__main__")' "$@"
