# Architecture Monorepo

A public showcase of software architecture patterns, each demonstrated by a self-contained, runnable project that can run locally and be deployed to the cloud on demand.

## Language

**Pattern**:
A named software architecture approach (code-level, such as hexagonal; or system-level, such as microservices) that one or more **Examples** demonstrate.
_Avoid_: Architecture, style

**Example**:
One self-contained, runnable project in the monorepo that demonstrates one **Pattern** and is written in one language, or several where mixing languages is part of the **Pattern**.
_Avoid_: Project, app, demo, sample

**Service**:
One running process inside an **Example**; a code-level **Example** usually has one, a system-level **Example** has several.
_Avoid_: App, microservice (when meaning the unit generically)
