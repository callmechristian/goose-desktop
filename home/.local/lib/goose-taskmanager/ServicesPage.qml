// The Services page: every user service with Start, Stop, Restart, a switch for "starts at login" and a
// read-only log; the System scope lists the machine's services, read-only. It is StartupPage in
// services mode (same table, rows, menu and dialogs); see StartupPage for how TaskManager wires it:
//     ServicesPage { tm: tm }
// The page has no controls of its own: `searchText`, `scope` and `filter` (with `scopeModel` and
// `filterModel`) are bound by TaskManager's page header, and tm.servicesScope is what tells the sampler
// which scope to send.
StartupPage {
    mode: "services"
    sort: ({column: "name", descending: false})
}
