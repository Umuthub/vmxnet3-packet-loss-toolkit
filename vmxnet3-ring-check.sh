#!/bin/sh
# vmxnet3-ring-check.sh
# ESXi uzerinde calistirilir (SSH). Sadece okuma yapar.
# Bu host'taki, adinda verilen kalip gecen tum VM portlari icin VMXNET3 Rx ring
# boyutunu ve doluluk sayaclarini listeler.
#
# Kullanim:
#   sh vmxnet3-ring-check.sh EXC
#   sh vmxnet3-ring-check.sh "EXC|SQL"
#
# Guest icinde baslatilmamis bir adapter icin
# "VSISHCmdGetInt():Get failed: Not supported" doner; bu hata degil,
# o vNIC'in guest'te kullanilmadigini gosterir.

PATTERN="${1:?Kullanim: sh vmxnet3-ring-check.sh <VM adi kalibi>}"

# net-stats -l: port no, type, subtype, switch, MAC, clientName
net-stats -l | grep -iE "$PATTERN" | while read port t s sw mac name rest; do
  # port = port numarasi, sw = portset adi (orn. DvsPortset-2), name = VM.ethX
  echo "== $name ($port)"
  # VMXNET3 Rx ozetinden yalnizca ring boyutu ve doluluk satirlarini al
  vsish -e get /net/portsets/$sw/ports/$port/vmxnet3/rxSummary \
    | grep -E "ring size|ring is full|running out"
done
