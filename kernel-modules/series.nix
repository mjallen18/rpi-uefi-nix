# The patch set for one kernel version. The series is exported once per
# supported release, as hosts don't all move to a new kernel at the same time.
version: if builtins.compareVersions version "7.4" < 0 then ./patches/7.3 else ./patches/7.4
