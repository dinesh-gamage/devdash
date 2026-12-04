// Redis and MongoDB for DB Explorer. Each takes one JSON request on stdin and fills the same output document as
// SQL Server, so the app shows results in the same grid.
package main

import (
	"context"
	"encoding/json"
	"fmt"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/redis/go-redis/v9"
	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"
)

type engineRequest struct {
	Op      string   `json:"op"`      // redis: databases, keys, get, cmd. mongo: databases, collections, find, count
	Pattern string   `json:"pattern"` // redis keys
	Key     string   `json:"key"`     // redis get
	Args    []string `json:"args"`    // redis cmd
	DB      string   `json:"db"`      // mongo database
	Coll    string   `json:"coll"`    // mongo collection
	Filter  string   `json:"filter"`  // mongo filter (extended JSON)
	Sort    string   `json:"sort"`    // mongo sort (extended JSON)
	Limit   int64    `json:"limit"`
}

func str(s string) *string { return &s }

func (o *output) table(cols []string, rows [][]*string, total int) {
	rs := &resultSet{Batch: 1, Columns: []column{}, Rows: rows, TotalRows: total}
	for _, c := range cols {
		rs.Columns = append(rs.Columns, column{Name: c, Type: ""})
	}
	o.ResultSets = append(o.ResultSets, rs)
}

func newOutput() *output {
	return &output{ResultSets: []*resultSet{}, Messages: []message{}, OK: true, Batches: 1}
}

func finishOutput(ctx context.Context, out *output, start time.Time) *output {
	out.Ms = time.Since(start).Milliseconds()
	if ctx.Err() != nil {
		out.Cancelled = true
		out.OK = false
	}
	return out
}

// MARK: Redis

type quietLogger struct{}

func (quietLogger) Printf(context.Context, string, ...any) {}

func runRedis(ctx context.Context, host string, port int, user, password, database string, raw []byte, maxRows, timeout int) *output {
	redis.SetLogger(quietLogger{})
	start := time.Now()
	out := newOutput()
	var req engineRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		out.addError(err, 0)
		return finishOutput(ctx, out, start)
	}
	db, _ := strconv.Atoi(database)
	c := redis.NewClient(&redis.Options{
		Addr: fmt.Sprintf("%s:%d", host, port), Username: user, Password: password, DB: db,
		DialTimeout: time.Duration(timeout) * time.Second, ReadTimeout: 30 * time.Second,
	})
	defer c.Close()
	if v, err := c.Info(ctx, "server").Result(); err == nil {
		for _, line := range strings.Split(v, "\n") {
			if strings.HasPrefix(line, "redis_version:") {
				out.ServerVersion = "Redis " + strings.TrimSpace(strings.TrimPrefix(line, "redis_version:"))
			}
		}
	} else {
		out.addError(err, 0)
		return finishOutput(ctx, out, start)
	}
	out.Database = strconv.Itoa(db)

	switch req.Op {
	case "databases":
		// "db0:keys=12,expires=0,avg_ttl=0"
		info, err := c.Info(ctx, "keyspace").Result()
		if err != nil {
			out.addError(err, 1)
			break
		}
		counts := map[int]string{}
		for _, line := range strings.Split(info, "\n") {
			line = strings.TrimSpace(line)
			if !strings.HasPrefix(line, "db") {
				continue
			}
			parts := strings.SplitN(line, ":", 2)
			n, _ := strconv.Atoi(strings.TrimPrefix(parts[0], "db"))
			for _, kv := range strings.Split(parts[1], ",") {
				if strings.HasPrefix(kv, "keys=") {
					counts[n] = strings.TrimPrefix(kv, "keys=")
				}
			}
		}
		total := 16
		if v, err := c.ConfigGet(ctx, "databases").Result(); err == nil {
			if n, err := strconv.Atoi(v["databases"]); err == nil && n > 0 {
				total = n
			}
		}
		rows := [][]*string{}
		for i := 0; i < total; i++ {
			k := counts[i]
			if k == "" {
				k = "0"
			}
			rows = append(rows, []*string{str(strconv.Itoa(i)), str(k)})
		}
		out.table([]string{"db", "keys"}, rows, len(rows))
	case "keys":
		pattern := req.Pattern
		if pattern == "" {
			pattern = "*"
		}
		var keys []string
		iter := c.Scan(ctx, 0, pattern, 500).Iterator()
		for iter.Next(ctx) {
			keys = append(keys, iter.Val())
			if len(keys) >= maxRows {
				break
			}
		}
		if err := iter.Err(); err != nil {
			out.addError(err, 1)
			break
		}
		sort.Strings(keys)
		pipe := c.Pipeline()
		types := make([]*redis.StatusCmd, len(keys))
		ttls := make([]*redis.DurationCmd, len(keys))
		for i, k := range keys {
			types[i] = pipe.Type(ctx, k)
			ttls[i] = pipe.TTL(ctx, k)
		}
		pipe.Exec(ctx)
		rows := [][]*string{}
		for i, k := range keys {
			ttl := "none"
			if d := ttls[i].Val(); d > 0 {
				ttl = d.Round(time.Second).String()
			}
			rows = append(rows, []*string{str(k), str(types[i].Val()), str(ttl)})
		}
		out.table([]string{"key", "type", "ttl"}, rows, len(rows))
	case "get":
		t, err := c.Type(ctx, req.Key).Result()
		if err != nil {
			out.addError(err, 1)
			break
		}
		lim := int64(maxRows)
		switch t {
		case "string":
			v, err := c.Get(ctx, req.Key).Result()
			if err != nil {
				out.addError(err, 1)
				break
			}
			out.table([]string{"value"}, [][]*string{{str(v)}}, 1)
		case "hash":
			m, err := c.HGetAll(ctx, req.Key).Result()
			if err != nil {
				out.addError(err, 1)
				break
			}
			fields := make([]string, 0, len(m))
			for f := range m {
				fields = append(fields, f)
			}
			sort.Strings(fields)
			rows := [][]*string{}
			for _, f := range fields {
				rows = append(rows, []*string{str(f), str(m[f])})
			}
			out.table([]string{"field", "value"}, rows, len(rows))
		case "list":
			n, _ := c.LLen(ctx, req.Key).Result()
			vs, err := c.LRange(ctx, req.Key, 0, lim-1).Result()
			if err != nil {
				out.addError(err, 1)
				break
			}
			rows := [][]*string{}
			for i, v := range vs {
				rows = append(rows, []*string{str(strconv.Itoa(i)), str(v)})
			}
			out.table([]string{"index", "value"}, rows, int(n))
		case "set":
			vs, err := c.SMembers(ctx, req.Key).Result()
			if err != nil {
				out.addError(err, 1)
				break
			}
			sort.Strings(vs)
			rows := [][]*string{}
			for _, v := range vs {
				rows = append(rows, []*string{str(v)})
			}
			out.table([]string{"member"}, rows, len(rows))
		case "zset":
			n, _ := c.ZCard(ctx, req.Key).Result()
			vs, err := c.ZRangeWithScores(ctx, req.Key, 0, lim-1).Result()
			if err != nil {
				out.addError(err, 1)
				break
			}
			rows := [][]*string{}
			for _, z := range vs {
				rows = append(rows, []*string{str(fmt.Sprint(z.Member)), str(strconv.FormatFloat(z.Score, 'f', -1, 64))})
			}
			out.table([]string{"member", "score"}, rows, int(n))
		case "stream":
			n, _ := c.XLen(ctx, req.Key).Result()
			vs, err := c.XRangeN(ctx, req.Key, "-", "+", lim).Result()
			if err != nil {
				out.addError(err, 1)
				break
			}
			rows := [][]*string{}
			for _, m := range vs {
				b, _ := json.Marshal(m.Values)
				rows = append(rows, []*string{str(m.ID), str(string(b))})
			}
			out.table([]string{"id", "fields"}, rows, int(n))
		case "none":
			out.addError(fmt.Errorf("the key %q does not exist", req.Key), 1)
		default:
			out.addError(fmt.Errorf("keys of type %s are not shown yet", t), 1)
		}
	case "cmd":
		if len(req.Args) == 0 {
			out.addError(fmt.Errorf("no command"), 1)
			break
		}
		args := make([]any, len(req.Args))
		for i, a := range req.Args {
			args[i] = a
		}
		v, err := c.Do(ctx, args...).Result()
		if err != nil && err != redis.Nil {
			out.addError(err, 1)
			break
		}
		rows := [][]*string{}
		flatten(v, "", &rows)
		if err == redis.Nil {
			rows = append(rows, []*string{str(""), nil})
		}
		out.table([]string{"#", "value"}, rows, len(rows))
	default:
		out.addError(fmt.Errorf("unknown redis op %q", req.Op), 0)
	}
	return finishOutput(ctx, out, start)
}

// flatten turns a Redis reply into rows: nested arrays get "1.2"-style positions.
func flatten(v any, prefix string, rows *[][]*string) {
	switch x := v.(type) {
	case []any:
		for i, e := range x {
			p := strconv.Itoa(i + 1)
			if prefix != "" {
				p = prefix + "." + p
			}
			flatten(e, p, rows)
		}
	case map[any]any:
		for k, e := range x {
			flatten(e, prefix+fmt.Sprint(k), rows)
		}
	case nil:
		*rows = append(*rows, []*string{str(prefix), nil})
	default:
		if prefix == "" {
			prefix = "1"
		}
		*rows = append(*rows, []*string{str(prefix), str(fmt.Sprint(x))})
	}
}

// MARK: MongoDB

func runMongo(ctx context.Context, host string, port int, user, password string, raw []byte, maxRows, timeout int) *output {
	start := time.Now()
	out := newOutput()
	var req engineRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		out.addError(err, 0)
		return finishOutput(ctx, out, start)
	}
	opts := options.Client().ApplyURI(fmt.Sprintf("mongodb://%s:%d/?directConnection=true", host, port)).
		SetConnectTimeout(time.Duration(timeout) * time.Second).
		SetServerSelectionTimeout(time.Duration(timeout) * time.Second).
		SetAppName("DevDash")
	if user != "" {
		opts.SetAuth(options.Credential{Username: user, Password: password})
	}
	client, err := mongo.Connect(opts)
	if err != nil {
		out.addError(err, 0)
		return finishOutput(ctx, out, start)
	}
	defer client.Disconnect(context.Background())

	var build bson.M
	if err := client.Database("admin").RunCommand(ctx, bson.D{{Key: "buildInfo", Value: 1}}).Decode(&build); err != nil {
		out.addError(err, 0)
		return finishOutput(ctx, out, start)
	}
	out.ServerVersion = fmt.Sprintf("MongoDB %v", build["version"])

	switch req.Op {
	case "databases":
		names, err := client.ListDatabaseNames(ctx, bson.D{})
		if err != nil {
			out.addError(err, 1)
			break
		}
		rows := [][]*string{}
		for _, n := range names {
			rows = append(rows, []*string{str(n)})
		}
		out.table([]string{"database"}, rows, len(rows))
	case "collections":
		names, err := client.Database(req.DB).ListCollectionNames(ctx, bson.D{})
		if err != nil {
			out.addError(err, 1)
			break
		}
		sort.Strings(names)
		rows := [][]*string{}
		for _, n := range names {
			rows = append(rows, []*string{str(n)})
		}
		out.table([]string{"collection"}, rows, len(rows))
	case "find", "count":
		filter := bson.D{}
		if strings.TrimSpace(req.Filter) != "" {
			if err := bson.UnmarshalExtJSON([]byte(req.Filter), false, &filter); err != nil {
				out.addError(fmt.Errorf("the filter is not valid JSON: %w", err), 1)
				break
			}
		}
		coll := client.Database(req.DB).Collection(req.Coll)
		total, _ := coll.CountDocuments(ctx, filter)
		if req.Op == "count" {
			out.table([]string{"count"}, [][]*string{{str(strconv.FormatInt(total, 10))}}, 1)
			break
		}
		fo := options.Find()
		lim := req.Limit
		if lim <= 0 || lim > int64(maxRows) {
			lim = int64(maxRows)
		}
		fo.SetLimit(lim)
		if strings.TrimSpace(req.Sort) != "" {
			var s bson.D
			if err := bson.UnmarshalExtJSON([]byte(req.Sort), false, &s); err != nil {
				out.addError(fmt.Errorf("the sort is not valid JSON: %w", err), 1)
				break
			}
			fo.SetSort(s)
		}
		cur, err := coll.Find(ctx, filter, fo)
		if err != nil {
			out.addError(err, 1)
			break
		}
		var docs []bson.D
		if err := cur.All(ctx, &docs); err != nil {
			out.addError(err, 1)
			break
		}
		// Columns: top-level fields in first-seen order, then the whole document as JSON.
		cols := []string{}
		seen := map[string]bool{}
		for _, d := range docs {
			for _, e := range d {
				if !seen[e.Key] {
					seen[e.Key] = true
					cols = append(cols, e.Key)
				}
			}
		}
		rows := [][]*string{}
		for _, d := range docs {
			m := map[string]any{}
			for _, e := range d {
				m[e.Key] = e.Value
			}
			row := []*string{}
			for _, k := range cols {
				v, ok := m[k]
				if !ok {
					row = append(row, nil)
					continue
				}
				row = append(row, str(extJSON(v)))
			}
			b, _ := bson.MarshalExtJSON(d, false, false)
			row = append(row, str(string(b)))
			rows = append(rows, row)
		}
		out.table(append(cols, "document"), rows, int(total))
	default:
		out.addError(fmt.Errorf("unknown mongodb op %q", req.Op), 0)
	}
	return finishOutput(ctx, out, start)
}

// extJSON shows a value as relaxed extended JSON; plain strings without quotes.
func extJSON(v any) string {
	if s, ok := v.(string); ok {
		return s
	}
	b, err := bson.MarshalExtJSON(bson.D{{Key: "v", Value: v}}, false, false)
	if err != nil {
		return fmt.Sprint(v)
	}
	s := string(b)
	return strings.TrimSuffix(strings.TrimPrefix(s, `{"v":`), "}")
}
