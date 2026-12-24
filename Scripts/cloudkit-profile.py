"""Check Apple-issued macOS capabilities before adding optional CloudKit entitlements."""

import datetime
import plistlib
import sys
from pathlib import Path

CONTAINER = "iCloud.com.galapand.personos.context"
SERVICES = "com.apple.developer.icloud-services"
CONTAINERS = "com.apple.developer.icloud-container-identifiers"
ENVIRONMENT = "com.apple.developer.icloud-container-environment"
APPLICATION = "com.apple.application-identifier"
TEAM = "com.apple.developer.team-identifier"


def apply(profile, host, team, environment):
    permissions = profile["Entitlements"]
    app_id = team + ".com.personos.local"
    if (environment not in ("Development", "Production")
            or team not in profile["TeamIdentifier"]
            or permissions.get(APPLICATION) != app_id
            or profile["ExpirationDate"] <= datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
            or CONTAINER not in permissions.get(CONTAINERS, [])
            or "CloudKit" not in permissions.get(SERVICES, [])
            or environment not in permissions.get(ENVIRONMENT, [])):
        raise SystemExit("The macOS signing profile does not allow this team, app, container or environment.")
    host.update({APPLICATION: app_id, TEAM: team, SERVICES: ["CloudKit"], CONTAINERS: [CONTAINER],
                 ENVIRONMENT: environment})
    return host


if __name__ == "__main__":
    profile, host, team, environment = sys.argv[1:]
    target = Path(host)
    value = apply(plistlib.loads(Path(profile).read_bytes()), plistlib.loads(target.read_bytes()), team, environment)
    target.write_bytes(plistlib.dumps(value))
