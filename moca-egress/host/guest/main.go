// guest/main.go -- the smallest stand-in for a sandbox guest (moca MI1 I3).
//
// A real guest's per-VM listener is handed to moca-egress over the control socket by
// microvm-worker (deploy/microvm/moca-egress.service: "the worker hands each VM's listening
// socket over the control socket below"). This program does the same hand-off with moca's
// own control client, so no moca code is reimplemented: bind 127.0.0.1:3128 (the port the
// unit file documents as the guest's), Register it as vm "demo", and idle. Traffic to
// 127.0.0.1:3128 then goes through the proxy as that VM's egress.
//
// Build it inside moca's remote-worker module (checks.sh does):
//
//	go build -o /usr/local/bin/demo-guest ./demo-guest
//
// and run: demo-guest /run/moca-egress/control.sock
package main

import (
	"context"
	"fmt"
	"net"
	"os"
	"time"

	"github.com/rossoctl/moca/remote-worker/internal/egress/control"
)

func main() {
	sock := os.Args[1]
	ln, err := net.Listen("tcp", "127.0.0.1:3128")
	if err != nil {
		fmt.Fprintf(os.Stderr, "guest: listen: %v\n", err)
		os.Exit(1)
	}
	f, err := ln.(*net.TCPListener).File()
	if err != nil {
		fmt.Fprintf(os.Stderr, "guest: listener file: %v\n", err)
		os.Exit(1)
	}
	client := control.NewClient(sock)
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	if err := client.Register(ctx, "vm-demo", "sid-demo", nil, f); err != nil {
		fmt.Fprintf(os.Stderr, "guest: register: %v\n", err)
		os.Exit(1)
	}
	fmt.Println("guest: registered vm-demo, serving 127.0.0.1:3128")
	select {} // idle: the proxy owns the accepted connections, not this process
}
