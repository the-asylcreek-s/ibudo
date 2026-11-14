package main

import (
	"bufio"
	"encoding/base64"
	"encoding/json"
	"io"
)

func writeEvent(w io.Writer, e event) error {
	if len(e.Data) <= 64<<10 {
		return json.NewEncoder(w).Encode(e)
	}

	// Large snapshots otherwise leave a full base64 copy in encoding/json's
	// shared pool. Stream only the payload; metadata still uses the wire schema.
	data := e.Data
	e.Data = nil
	metadata, err := json.Marshal(e)
	if err != nil {
		return err
	}
	buffer := bufio.NewWriterSize(w, 32<<10)
	if _, err := buffer.Write(metadata[:len(metadata)-1]); err != nil {
		return err
	}
	if _, err := buffer.WriteString(`,"data":"`); err != nil {
		return err
	}
	encoded := base64.NewEncoder(base64.StdEncoding, buffer)
	if _, err := encoded.Write(data); err != nil {
		return err
	}
	if err := encoded.Close(); err != nil {
		return err
	}
	if _, err := buffer.WriteString("\"}\n"); err != nil {
		return err
	}
	return buffer.Flush()
}
