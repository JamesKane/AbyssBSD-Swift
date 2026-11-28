# Licences of what AbyssBSD uses

AbyssBSD's own code is BSD-2-Clause ([LICENSE](LICENSE), R-ADR-0007). Every dependency is listed
here **before** it is added.

| Dependency | Licence | Used by | How |
|---|---|---|---|
| Swift toolchain: compiler, stdlib (including the Embedded stdlib), clang, lld, swift-testing | Apache-2.0 with Runtime Library Exception | all | toolchain; the Embedded stdlib is linked into the loader and kernel |
| Otorongo | BSD-2-Clause | the desktop session, Installer.app | sibling repository, path dependency (ADR-0006) |
| FreeBSD 15.x base and packages | BSD and others, per package | the installed system | shipped unmodified |

Not used: anything GPL (never consulted, R-ADR-0007); Darling; GNUstep (LGPL, pending policy);
Apple APSL-2.0 sources (pending the personality's D0 decision on Q1).
