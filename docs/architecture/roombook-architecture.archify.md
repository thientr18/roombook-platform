# RoomBook on AWS {#roombook-on-aws}

RoomBook's architecture in three diagrams: the whole platform, the DevOps part and the app part.

@answer scope="Target design. Terraform, the server configuration and the releases, signed images included, are built; monitoring is in progress."
@meta locale=en feedback_links=false

## Whole platform {#whole-section}

@diagram architecture id=whole-platform source=roombook.architecture.json title="RoomBook on AWS: request path, releases and recovery"

## DevOps part {#devops-section}

@diagram architecture id=devops-part source=roombook-devops.architecture.json title="RoomBook DevOps: build, release, watch and recover"

## App part {#app-section}

@diagram architecture id=app-part source=roombook-app.architecture.json title="RoomBook app: request path, bookings and notices"
