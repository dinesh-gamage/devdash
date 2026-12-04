//
//  SQLDialect.swift
//  DevDash
//
//  The words of one database engine's SQL, used by highlighting and autocomplete.
//  Lists hold what people write today, not every reserved word.
//

import Foundation

final class SQLDialect: Sendable {
    /// Words that start a statement.
    let statementKeywords: [String]
    /// Words that continue a statement (clauses, joins, operators).
    let clauseKeywords: [String]
    let functions: [String]
    let types: [String]

    // Compiled once per dialect for the highlighter.
    let keywordRegex: NSRegularExpression
    let functionRegex: NSRegularExpression
    let typeRegex: NSRegularExpression

    init(statementKeywords: [String], clauseKeywords: [String], functions: [String], types: [String]) {
        self.statementKeywords = statementKeywords
        self.clauseKeywords = clauseKeywords
        self.functions = functions
        self.types = types
        func regex(_ words: [String]) -> NSRegularExpression {
            let alternatives = words.flatMap { $0.split(separator: " ").map(String.init) }
            return try! NSRegularExpression(pattern: "\\b(?:" + Set(alternatives).sorted().joined(separator: "|") + ")\\b",
                                            options: [.caseInsensitive])
        }
        keywordRegex = regex(statementKeywords + clauseKeywords)
        functionRegex = try! NSRegularExpression(pattern: "\\b(?:" + functions.joined(separator: "|") + ")(?=\\s*\\()",
                                                 options: [.caseInsensitive])
        typeRegex = regex(types)
    }

    /// Microsoft SQL Server (T-SQL).
    static let tsql = SQLDialect(
        statementKeywords: [
            "select", "insert into", "update", "delete from", "with", "declare", "set", "exec", "use", "create table",
            "create view", "create procedure", "create index", "alter table", "alter procedure", "drop table",
            "drop view", "drop procedure", "truncate table", "merge into", "if", "begin", "begin transaction",
            "commit", "rollback", "print", "return", "while", "go",
        ],
        clauseKeywords: [
            "from", "where", "and", "or", "not", "in", "exists", "between", "like", "is null", "is not null", "null",
            "as", "on", "join", "inner join", "left join", "right join", "full join", "cross join", "cross apply",
            "outer apply", "order by", "group by", "having", "distinct", "top", "union", "union all", "except",
            "intersect", "case", "when", "then", "else", "end", "asc", "desc", "values", "into", "set", "output",
            "offset", "fetch next", "rows only", "over", "partition by", "with (nolock)", "default", "primary key",
            "foreign key", "references", "identity", "constraint", "index", "table", "view", "procedure", "all",
            "any", "some", "collate", "pivot", "unpivot", "for json path", "for xml path", "option",
        ],
        functions: [
            "count", "sum", "avg", "min", "max", "cast", "convert", "try_cast", "try_convert", "isnull", "coalesce",
            "nullif", "iif", "choose", "getdate", "getutcdate", "sysdatetime", "sysutcdatetime", "dateadd", "datediff",
            "datepart", "datename", "eomonth", "format", "year", "month", "day", "len", "datalength", "left", "right",
            "substring", "charindex", "patindex", "replace", "stuff", "upper", "lower", "ltrim", "rtrim", "trim",
            "concat", "concat_ws", "string_agg", "string_split", "replicate", "reverse", "abs", "round", "ceiling",
            "floor", "power", "sqrt", "rand", "newid", "row_number", "rank", "dense_rank", "ntile", "lag", "lead",
            "first_value", "last_value", "json_value", "json_query", "openjson", "isjson", "object_id", "object_name",
            "db_name", "db_id", "schema_name", "scope_identity", "@@rowcount", "@@identity", "@@error", "@@spid",
        ],
        types: [
            "bigint", "int", "smallint", "tinyint", "bit", "decimal", "numeric", "money", "smallmoney", "float", "real",
            "date", "time", "datetime", "datetime2", "datetimeoffset", "smalldatetime", "char", "varchar", "nchar",
            "nvarchar", "text", "ntext", "binary", "varbinary", "uniqueidentifier", "xml", "sql_variant", "max",
        ]
    )
}

extension DBKind {
    var dialect: SQLDialect {
        // Only SQL Server runs SQL; the others get their own views. Kept as T-SQL so the editor still works.
        switch self {
        case .mssql, .mongodb, .redis: .tsql
        }
    }
}
