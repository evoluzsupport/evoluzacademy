'use client';
import { useCallback, useEffect, useState } from 'react';
import { match, usePortal } from '@/lib/store';
import { Avatar, Empty, Guard, PageHead } from '@/components/ui';
import { downloadCSV } from '@/lib/csv';
import { supabase } from '@/lib/supabase';

interface Log {
  id: number;
  at: string;
  user_name: string;
  user_role: string;
  action: string;
  details: string;
}

const PAGE = 500;
const when = (at: string) => new Date(at).toLocaleString('en-IN', { day: '2-digit', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit', hour12: true });
const roleName = (r: string) => r.charAt(0).toUpperCase() + r.slice(1);
// local calendar day, so the date filters match the times shown
const day = (at: string) => new Date(at).toLocaleDateString('en-CA');

export default function AuditLogsPage() {
  const { me } = usePortal();
  const [logs, setLogs] = useState<Log[]>([]);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(true);
  const [more, setMore] = useState(false);
  const [q, setQ] = useState('');
  const [user, setUser] = useState('');
  const [from, setFrom] = useState('');
  const [to, setTo] = useState('');

  const load = useCallback(async (before?: number) => {
    setBusy(true);
    let query = supabase.from('audit_logs').select('id,at,user_name,user_role,action,details').order('id', { ascending: false }).limit(PAGE);
    if (before) query = query.lt('id', before);
    const { data, error } = await query;
    setBusy(false);
    if (error) return setError(/audit_logs/.test(error.message) ? 'Audit logging is not set up yet. Run supabase/audit-logs.sql in the Supabase SQL editor, then refresh.' : error.message);
    setError('');
    setMore(data.length === PAGE);
    setLogs((cur) => (before ? [...cur, ...(data as Log[])] : (data as Log[])));
  }, []);

  const admin = me?.kind === 'admin';
  useEffect(() => {
    if (admin) void load();
  }, [admin, load]);

  const names = [...new Set(logs.map((l) => l.user_name))].sort((a, b) => a.localeCompare(b));
  const shown = logs.filter(
    (l) => (!user || l.user_name === user) && (!from || day(l.at) >= from) && (!to || day(l.at) <= to) && match(q, l.user_name, l.user_role, l.action, l.details)
  );

  return (
    <Guard kinds={['admin']}>
      <PageHead
        title="Audit Logs"
        desc="Who did what, and when."
        actions={
          <>
            <button className="btn" onClick={() => void load()} disabled={busy}>Refresh</button>
            <button className="btn" disabled={!shown.length} onClick={() => downloadCSV([['Name', 'Role', 'Action', 'Details', 'Time'], ...shown.map((l) => [l.user_name, roleName(l.user_role), l.action, l.details, when(l.at)])], 'evoluz-audit-logs.csv')}>
              Export CSV
            </button>
          </>
        }
      />

      <div className="toolbar" style={{ marginBottom: 15, flexWrap: 'wrap' }}>
        <input className="input" placeholder="Search activity..." aria-label="Search activity" value={q} onChange={(e) => setQ(e.target.value)} />
        <select className="select" aria-label="User" value={user} onChange={(e) => setUser(e.target.value)}>
          <option value="">All users</option>
          {names.map((n) => <option key={n}>{n}</option>)}
        </select>
        <input className="input" type="date" aria-label="From date" title="From date" value={from} onChange={(e) => setFrom(e.target.value)} />
        <input className="input" type="date" aria-label="To date" title="To date" value={to} onChange={(e) => setTo(e.target.value)} />
        <span className="subtle">{shown.length} of {logs.length}{more ? '+' : ''} entries</span>
      </div>

      <section className="card table-card">
        {error ? (
          <Empty>{error}</Empty>
        ) : (
          <div className="table-wrap">
            <table className="table">
              <thead>
                <tr><th>Name</th><th>Role</th><th>Action</th><th>Time</th></tr>
              </thead>
              <tbody>
                {shown.map((l) => (
                  <tr key={l.id}>
                    <td><div className="person"><Avatar name={l.user_name} />{l.user_name}</div></td>
                    <td>{roleName(l.user_role)}</td>
                    <td>
                      {l.action}
                      {l.details && <><br /><small className="subtle">{l.details}</small></>}
                    </td>
                    <td style={{ whiteSpace: 'nowrap' }}>{when(l.at)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
        {!error && !shown.length && <Empty>{busy ? 'Loading…' : 'No activity to show.'}</Empty>}
        {!error && more && (
          <div style={{ textAlign: 'center', padding: 12 }}>
            <button className="btn" disabled={busy} onClick={() => void load(logs[logs.length - 1].id)}>Load older entries</button>
          </div>
        )}
      </section>
    </Guard>
  );
}
