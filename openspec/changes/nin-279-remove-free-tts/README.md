# nin-279-remove-free-tts

Remove the free-tts skill download and the edge-tts venv install from the hardened template, `create-vm.sh` and `verify-vm.sh` — new VMs do not get them, verification no longer expects them, and no unpinned skill/tool download remains in the creation path (NIN-263 dispositions F-01 + F-13).
