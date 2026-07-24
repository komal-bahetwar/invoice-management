using Aspire.Hosting;
using Microsoft.Extensions.Hosting;
using Projects;

var builder = DistributedApplication.CreateBuilder(args);

// Add a secret parameter for the SQL password
var sqlPassword = builder.AddParameter("sql-password", secret: true);

// Pass the password parameter to the SQL Server resource
var sqlServer = builder.AddSqlServer("sqlserver", password: sqlPassword, port: 1433)
    .WithDataVolume()
    .WithDbGate()
    .AddDatabase("InvoiceManagement");

// API
var api = builder.AddProject<InvoiceManagement_Api>("api")
    .WithReference(sqlServer)
    .WaitFor(sqlServer);
//
// IResourceBuilder<SeqResource> seq = null!;
// if (builder.Environment.IsDevelopment())
// {
//     // Seq (structured logging)
//     seq = builder.AddSeq("seq", port: 5341);
//     
//     api.WithReference(seq)
//         .WaitFor(seq);
// }



await builder.Build().RunAsync();
