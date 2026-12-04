// dbquery runs a SQL Server script for DevDash's DB Explorer and prints every result set,
// message and error as one JSON document.
//
//	dbquery --host 127.0.0.1 --port 1433 --user sa [--database dev] [--trust-cert] [--max-rows 50000] < script.sql
//
// The password comes from DEVDASH_DB_PASSWORD. The script is split on GO lines and every batch
// runs on one connection, so USE, variables and temp tables carry across statements.
// SIGTERM/SIGINT cancels the running query and still prints what was read so far.
package main

import (
	"context"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net/url"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/golang-sql/sqlexp"
	mssql "github.com/microsoft/go-mssqldb"
	"github.com/microsoft/go-mssqldb/batch"
)

type column struct {
	Name string `json:"name"`
	Type string `json:"type"`
}

type resultSet struct {
	Batch     int         `json:"batch"`
	Columns   []column    `json:"columns"`
	Rows      [][]*string `json:"rows"`
	TotalRows int         `json:"totalRows"`
}

type message struct {
	Kind  string `json:"kind"` // info | rows | error
	Text  string `json:"text"`
	Batch int    `json:"batch"`
	Line  int    `json:"line,omitempty"`
}

type output struct {
	ResultSets    []*resultSet `json:"resultSets"`
	Messages      []message    `json:"messages"`
	Batches       int          `json:"batches"`
	Database      string       `json:"database,omitempty"`
	ServerVersion string       `json:"serverVersion,omitempty"`
	OK            bool         `json:"ok"`
	Cancelled     bool         `json:"cancelled"`
	Ms            int64        `json:"ms"`
}

func main() {
	host := flag.String("host", "127.0.0.1", "server host")
	port := flag.Int("port", 1433, "server port")
	user := flag.String("user", "sa", "login")
	database := flag.String("database", "", "initial database")
	trust := flag.Bool("trust-cert", false, "trust the server certificate")
	maxRows := flag.Int("max-rows", 50000, "rows kept per result set")
	loginTimeout := flag.Int("timeout", 15, "login timeout in seconds")
	engine := flag.String("engine", "mssql", "mssql, redis or mongodb")
	flag.Parse()

	// Redis and MongoDB read one JSON request from stdin and print the same output document.
	if *engine == "redis" || *engine == "mongodb" {
		req, err := io.ReadAll(os.Stdin)
		if err != nil {
			fail(err)
		}
		ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
		defer stop()
		var out *output
		if *engine == "redis" {
			out = runRedis(ctx, *host, *port, *user, os.Getenv("DEVDASH_DB_PASSWORD"), *database, req, *maxRows, *loginTimeout)
		} else {
			out = runMongo(ctx, *host, *port, *user, os.Getenv("DEVDASH_DB_PASSWORD"), req, *maxRows, *loginTimeout)
		}
		if err := json.NewEncoder(os.Stdout).Encode(out); err != nil {
			fail(err)
		}
		return
	}

	script, err := io.ReadAll(os.Stdin)
	if err != nil {
		fail(err)
	}

	q := url.Values{}
	if *database != "" {
		q.Set("database", *database)
	}
	if *trust {
		q.Set("TrustServerCertificate", "true")
	}
	q.Set("dial timeout", strconv.Itoa(*loginTimeout))
	q.Set("app name", "DevDash")
	u := url.URL{
		Scheme:   "sqlserver",
		User:     url.UserPassword(*user, os.Getenv("DEVDASH_DB_PASSWORD")),
		Host:     fmt.Sprintf("%s:%d", *host, *port),
		RawQuery: q.Encode(),
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()

	out := run(ctx, u.String(), string(script), *maxRows)
	enc := json.NewEncoder(os.Stdout)
	if err := enc.Encode(out); err != nil {
		fail(err)
	}
}

func fail(err error) {
	fmt.Fprintln(os.Stderr, err)
	os.Exit(2)
}

func run(ctx context.Context, dsn, script string, maxRows int) *output {
	start := time.Now()
	out := &output{ResultSets: []*resultSet{}, Messages: []message{}, OK: true}
	defer func() {
		out.Ms = time.Since(start).Milliseconds()
		out.Cancelled = ctx.Err() != nil
		if out.Cancelled {
			out.OK = false
			out.Messages = append(out.Messages, message{Kind: "error", Text: "Query cancelled."})
		}
	}()

	db, err := sql.Open("sqlserver", dsn)
	if err != nil {
		out.addError(err, 0)
		return out
	}
	defer db.Close()
	conn, err := db.Conn(ctx)
	if err != nil {
		out.addError(err, 0)
		return out
	}
	defer conn.Close()

	batches := batch.Split(script, "GO")
	for i, b := range batches {
		if strings.TrimSpace(b) == "" {
			continue
		}
		out.Batches++
		if !runBatch(ctx, conn, b, i+1, maxRows, out) || ctx.Err() != nil {
			break // like sqlcmd -b: stop at the first failing batch
		}
	}

	if ctx.Err() == nil {
		var name, version sql.NullString
		if err := conn.QueryRowContext(ctx, "select db_name(), cast(serverproperty('ProductVersion') as nvarchar(64)) + ' ' + cast(serverproperty('Edition') as nvarchar(128))").Scan(&name, &version); err == nil {
			out.Database, out.ServerVersion = name.String, version.String
		}
	}
	return out
}

// runBatch reads every message of one batch in order. Returns false when the batch had an error.
func runBatch(ctx context.Context, conn *sql.Conn, text string, n, maxRows int, out *output) bool {
	ret := &sqlexp.ReturnMessage{}
	rows, err := conn.QueryContext(ctx, text, ret)
	if err != nil {
		out.addError(err, n)
		return false
	}
	defer rows.Close()

	ok := true
	first := true
	for more := true; more; {
		switch m := ret.Message(ctx).(type) {
		case sqlexp.MsgNotice:
			out.Messages = append(out.Messages, message{Kind: "info", Text: m.Message.String(), Batch: n})
		case sqlexp.MsgError:
			out.addError(m.Error, n)
			ok = false
		case sqlexp.MsgRowsAffected:
			word := "rows"
			if m.Count == 1 {
				word = "row"
			}
			out.Messages = append(out.Messages, message{Kind: "rows", Text: fmt.Sprintf("(%d %s affected)", m.Count, word), Batch: n})
		case sqlexp.MsgNextResultSet:
			more = rows.NextResultSet()
			if err := rows.Err(); err != nil {
				out.addError(err, n)
				ok = false
			}
			first = true
		case sqlexp.MsgNext:
			if !first {
				continue
			}
			first = false
			if err := readResultSet(rows, n, maxRows, out); err != nil {
				out.addError(err, n)
				ok = false
			}
		default:
			if ctx.Err() != nil {
				return false
			}
		}
	}
	return ok
}

func readResultSet(rows *sql.Rows, n, maxRows int, out *output) error {
	types, err := rows.ColumnTypes()
	if err != nil {
		return err
	}
	set := &resultSet{Batch: n, Rows: [][]*string{}}
	for _, t := range types {
		set.Columns = append(set.Columns, column{Name: t.Name(), Type: strings.ToLower(t.DatabaseTypeName())})
	}
	out.ResultSets = append(out.ResultSets, set)

	values := make([]any, len(types))
	ptrs := make([]any, len(types))
	for i := range values {
		ptrs[i] = &values[i]
	}
	for rows.Next() {
		set.TotalRows++
		if set.TotalRows > maxRows {
			continue // keep reading so the count is right and the connection stays usable
		}
		if err := rows.Scan(ptrs...); err != nil {
			return err
		}
		row := make([]*string, len(values))
		for i, v := range values {
			row[i] = format(v, set.Columns[i].Type)
		}
		set.Rows = append(set.Rows, row)
	}
	return rows.Err()
}

// format turns a scanned value into display text; nil is SQL NULL.
func format(v any, dbType string) *string {
	var s string
	switch x := v.(type) {
	case nil:
		return nil
	case []byte:
		switch dbType {
		case "decimal", "numeric", "money", "smallmoney":
			s = string(x)
		case "uniqueidentifier":
			var g mssql.UniqueIdentifier
			if g.Scan(x) == nil {
				s = g.String()
			} else {
				s = "0x" + strings.ToUpper(hex.EncodeToString(x))
			}
		default:
			s = "0x" + strings.ToUpper(hex.EncodeToString(x))
		}
	case time.Time:
		switch dbType {
		case "date":
			s = x.Format("2006-01-02")
		case "time":
			s = x.Format("15:04:05.9999999")
		case "datetimeoffset":
			s = x.Format("2006-01-02 15:04:05.9999999 -07:00")
		default:
			s = x.Format("2006-01-02 15:04:05.999")
		}
	case bool:
		s = "0"
		if x {
			s = "1"
		}
	case float64:
		s = strconv.FormatFloat(x, 'g', -1, 64)
	case float32:
		s = strconv.FormatFloat(float64(x), 'g', -1, 32)
	default:
		s = fmt.Sprint(x)
	}
	return &s
}

func (o *output) addError(err error, batch int) {
	o.OK = false
	var e mssql.Error
	if errors.As(err, &e) {
		o.Messages = append(o.Messages, message{
			Kind:  "error",
			Text:  fmt.Sprintf("Msg %d, Level %d, State %d, Line %d\n%s", e.Number, e.Class, e.State, e.LineNo, e.Message),
			Batch: batch,
			Line:  int(e.LineNo),
		})
		return
	}
	if errors.Is(err, context.Canceled) {
		return // reported once as "Query cancelled."
	}
	o.Messages = append(o.Messages, message{Kind: "error", Text: err.Error(), Batch: batch})
}
