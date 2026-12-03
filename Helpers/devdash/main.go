// devdash: command line client for the DevDash app.
// Sends the arguments to the running app over its Unix socket and prints what it answers.
// All work (and every secret check) happens in the app. See DevDash/Core/IPC/ControlServer.swift.
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"time"
)

const bundleID = "dinesh.gamage.DevDash"

func socketPath() string {
	home, _ := os.UserHomeDir()
	return filepath.Join(home, "Library", "Application Support", "DevDash", "control.sock")
}

func connect() (net.Conn, error) {
	c, err := net.Dial("unix", socketPath())
	if err == nil {
		return c, nil
	}
	// Not running: start the app and wait for its socket.
	fmt.Fprintln(os.Stderr, "Starting DevDash…")
	if err := exec.Command("open", "-g", "-b", bundleID).Run(); err != nil {
		return nil, fmt.Errorf("DevDash is not running and could not be started: %v", err)
	}
	for i := 0; i < 60; i++ {
		time.Sleep(500 * time.Millisecond)
		if c, err = net.Dial("unix", socketPath()); err == nil {
			return c, nil
		}
	}
	return nil, fmt.Errorf("DevDash did not answer on %s", socketPath())
}

func main() {
	conn, err := connect()
	if err != nil {
		fmt.Fprintln(os.Stderr, "devdash:", err)
		os.Exit(1)
	}
	defer conn.Close()

	cwd, _ := os.Getwd()
	args := os.Args[1:]
	if args == nil {
		args = []string{}
	}
	req, _ := json.Marshal(map[string]any{"args": args, "cwd": cwd})
	if _, err := conn.Write(append(req, '\n')); err != nil {
		fmt.Fprintln(os.Stderr, "devdash:", err)
		os.Exit(1)
	}

	sc := bufio.NewScanner(conn)
	sc.Buffer(make([]byte, 1<<20), 64<<20)
	for sc.Scan() {
		var msg struct {
			Out  *string `json:"out"`
			Err  *string `json:"err"`
			Exit *int    `json:"exit"`
		}
		if json.Unmarshal(sc.Bytes(), &msg) != nil {
			continue
		}
		switch {
		case msg.Out != nil:
			os.Stdout.WriteString(*msg.Out)
		case msg.Err != nil:
			os.Stderr.WriteString(*msg.Err)
		case msg.Exit != nil:
			os.Exit(*msg.Exit)
		}
	}
	fmt.Fprintln(os.Stderr, "devdash: DevDash closed the connection")
	os.Exit(1)
}
