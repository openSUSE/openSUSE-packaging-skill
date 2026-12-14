"""Which repo/arch of an OBS build counts, shared by gate.sh --obs-build and
`geectl build verdict` so the gate and the leaf judge the same set (parallel implementations, kept in agreement by tests): Tumbleweed/Factory
on x86_64 and aarch64, Leap 16 too for a submission to a Leap target, unless
widened, and how the package's link origin builds each of them. Imported, not
run."""

import re

FACTORY_REPO = re.compile(r"openSUSE_(Factory(_\w+)?|Tumbleweed)")
LEAP16_REPO = re.compile(r"(openSUSE_Leap_)?16\.\d+")
LEAP_REPO = re.compile(r"(openSUSE_Leap_)?\d+\.\d+")
# a submission to one of these judges Leap 16; to devel or Factory a Leap red
# is a note, never red or pending
LEAP_TARGET = re.compile(r"openSUSE:(Leap|Backports|Step|Maintenance)(:|$)|SUSE:")
ARCHES = {"x86_64", "aarch64"}
# the origin's code for a repo/arch it does not build: disabled only, since
# excluded follows the spec, whose ExclusiveArch the change may edit
OFF = {"disabled"}


def factory(prj, repo):
    """Whether repo of project prj is a Tumbleweed/Factory repository."""
    return bool(FACTORY_REPO.fullmatch(repo)) or (
        repo == "standard"
        and (prj == "openSUSE:Factory" or prj.startswith("openSUSE:Factory:"))
    )


def leap_target(prj):
    """Whether a submission to project prj judges Leap 16."""
    return bool(LEAP_TARGET.match(prj or ""))


def judged(prj, repo, arch, leap=True, repos=None, arches=None):
    """Whether repo/arch of a build in prj counts: a Tumbleweed or (with leap)
    Leap 16 repo, or one the compiled regex repos matches, on x86_64,
    aarch64 or an arch the compiled regex arches matches."""
    wanted = (
        factory(prj, repo)
        or (leap and LEAP16_REPO.fullmatch(repo))
        or (repos and repos.search(repo))
    )
    return bool(wanted) and (arch in ARCHES or bool(arches and arches.search(arch)))


def origin(link_target, pkg):
    """(project, package) the link target of pkg, else None. link_target is a
    `geectl remote link-target` payload ({target: {project, package} | null})."""
    target = (link_target or {}).get("target")
    if not target or not target.get("project"):
        return None
    return target["project"], target.get("package") or pkg


def codes(results, pkg):
    """{(repo, arch, flavor suffix): code} of pkg and its multibuild flavors
    in a `geectl build results` JSON payload."""
    out = {}
    for r in (results or {}).get("results", []):
        for s in r.get("statuses", []):
            name = s.get("package") or ""
            if name == pkg or name.startswith(pkg + ":"):
                key = (r.get("repository"), r.get("arch"), name[len(pkg) :])
                out[key] = s.get("code") or ""
    return out
