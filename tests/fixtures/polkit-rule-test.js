// node polkit-rule-test.js <rules file>: runs a polkit JavaScript rules file against a stub
// polkit object and prints one line per case: "<case> <result>".
const fs = require('fs');
const rules = [];
const polkit = { Result: { YES: 'yes', NO: 'no', AUTH_ADMIN: 'auth_admin', AUTH_ADMIN_KEEP: 'auth_admin_keep', NOT_HANDLED: null },
                 addRule: (f) => rules.push(f), log: () => {} };
new Function('polkit', fs.readFileSync(process.argv[2], 'utf8'))(polkit);
const subject = (o) => ({ local: true, active: true, user: 'ronin', groups: ['sudo'], ...o,
                          isInGroup(g) { return this.groups.includes(g); } });
const run = (id, s) => { for (const r of rules) { const v = r({ id }, s); if (v) return v; } return 'none'; };
const cases = {
  'admin-install': run('org.roninos.hub.install', subject({})),
  'admin-install-file': run('org.roninos.hub.install-file', subject({})),
  'admin-settings': run('org.roninos.hub.settings', subject({})),
  'admin-driver': run('org.roninos.hub.driver', subject({})),
  'admin-remove': run('org.roninos.hub.remove', subject({})),
  'admin-remove-extra': run('org.roninos.hub.remove-extra', subject({})),
  'admin-update': run('org.roninos.hub.update', subject({})),
  'admin-refresh': run('org.roninos.hub.refresh', subject({})),
  'admin-list-updates': run('org.roninos.hub.list-updates', subject({})),
  'admin-mount': run('org.roninos.hub.mount', subject({})),
  'admin-disks': run('org.roninos.hub.disks', subject({})),
  'not-sudo-mount': run('org.roninos.hub.mount', subject({ groups: ['users'] })),
  'remote-mount': run('org.roninos.hub.mount', subject({ local: false })),
  'admin-future': run('org.roninos.hub.some-future-action', subject({})),
  'not-sudo-refresh': run('org.roninos.hub.refresh', subject({ groups: ['users'] })),
  'admin-flatpak-install': run('org.freedesktop.Flatpak.app-install', subject({})),
  'admin-flatpak-appstream': run('org.freedesktop.Flatpak.appstream-update', subject({})),
  'admin-reboot': run('org.freedesktop.login1.reboot', subject({})),
  'admin-flatpak-modify-repo': run('org.freedesktop.Flatpak.modify-repo', subject({})),
  'inactive': run('org.roninos.hub.install', subject({ active: false })),
  'remote': run('org.roninos.hub.install', subject({ local: false })),
  'not-sudo': run('org.roninos.hub.install', subject({ groups: ['users'] })),
};
for (const [k, v] of Object.entries(cases)) console.log(k, v);
