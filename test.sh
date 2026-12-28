#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
swiftc Sources/Server.swift Tests/Integration.swift -o .build/integration
.build/integration
swiftc -D TEST Sources/{Server,Models,Controller,Direct,TurnWatch,FollowUp}.swift Tests/Queue.swift -o .build/queue
.build/queue
swiftc -D TEST Sources/{Server,Models,Controller,Direct,TurnWatch,FollowUp}.swift Tests/Watch.swift -o .build/watch
.build/watch
python3 Tests/Cockpit.py
python3 Tests/Direct.py
