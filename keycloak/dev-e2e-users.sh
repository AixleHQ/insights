#!/bin/bash
# DEV/E2E ONLY. Creates the known-password users used by packages/web/e2e and
# packages/api/db/seeds.rb (E2E fixtures). Run only by the docker-compose
# `keycloak-init` service; never copied into Dockerfile.keycloak or the realm
# import, so deployed environments never get these accounts.
set -u
KCADM=/opt/keycloak/bin/kcadm.sh
REALM=db90
PASSWORD="${E2E_USER_PASSWORD:-password123}"

echo "Waiting for Keycloak to start..."
until $KCADM config credentials --server http://localhost:8080 --realm master --user admin --password admin 2>/dev/null; do
  sleep 2
done

for spec in "e2e.po@example.com:Project Owner" \
            "e2e.pm@example.com:Project Member" \
            "e2e.target@example.com:Target Member"; do
  email="${spec%%:*}"
  last="${spec#*:}"
  existing=$($KCADM get users -r "$REALM" -q "username=$email" --fields id --format csv --noquotes 2>/dev/null)
  if [ -n "$existing" ]; then
    echo "E2E user $email already exists"
    continue
  fi
  $KCADM create users -r "$REALM" \
    -s "username=$email" -s "email=$email" -s firstName=E2E -s "lastName=$last" \
    -s enabled=true -s emailVerified=true \
  && $KCADM set-password -r "$REALM" --username "$email" --new-password "$PASSWORD" \
  && echo "Created E2E user $email"
done
