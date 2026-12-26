using System;
using System.Configuration;
using System.Data.SqlClient;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Threading;

// SyncEngine builds SQL from numeric query ranges using the worker's culture.
// Run it with its own .config and assembly lookup directory, as when launched directly.
public sealed class SyncEngineHost : MarshalByRefObject
{
    public static int Main(string[] args)
    {
        string bin = Environment.CurrentDirectory;
        var setup = new AppDomainSetup {
            ApplicationBase = bin,
            ConfigurationFile = Path.Combine(bin, "SyncEngine.exe.config")
        };
        var domain = AppDomain.CreateDomain("SyncEngine", null, setup);
        var host = (SyncEngineHost)domain.CreateInstanceFromAndUnwrap(
            Assembly.GetExecutingAssembly().Location, typeof(SyncEngineHost).FullName);
        return host.Run(args);
    }

    public int Run(string[] args)
    {
        var culture = new CultureInfo("en-US", false);
        CultureInfo.DefaultThreadCurrentCulture = culture;
        Thread.CurrentThread.CurrentCulture = culture;

        // Set-AosSettings already wrote these values. Keep them off the process command line.
        var settings = ConfigurationManager.AppSettings;
        var connection = new SqlConnectionStringBuilder {
            DataSource = settings["DataAccess.DbServer"],
            InitialCatalog = settings["DataAccess.Database"],
            UserID = settings["DataAccess.SqlUser"],
            Password = settings["DataAccess.SqlPwd"],
            TrustServerCertificate = true
        };
        var options = new string[args.Length + 1];
        args.CopyTo(options, 0);
        options[args.Length] = "-connect=" + connection.ConnectionString;
        return AppDomain.CurrentDomain.ExecuteAssembly(
            Path.Combine(Environment.CurrentDirectory, "SyncEngine.exe"), options);
    }
}
