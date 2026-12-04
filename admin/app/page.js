async function getAdminData() {
  const apiUrl = process.env.NEXT_PUBLIC_API_URL || "http://localhost:8000";
  try {
    const [statsRes, usersRes] = await Promise.all([
      fetch(`${apiUrl}/api/v1/admin/stats`, { cache: "no-store" }),
      fetch(`${apiUrl}/api/v1/admin/users`, { cache: "no-store" }),
    ]);
    if (statsRes.ok && usersRes.ok) {
      return {
        statsData: await statsRes.json(),
        users: await usersRes.json(),
        live: true,
      };
    }
  } catch {
    // Fallback to sample data when backend is offline
  }
  return {
    statsData: {
      total_users: 1240,
      pro_subscribers: 185,
      ai_credits_used_today: 3420,
      storage_used_gb: 48.6,
    },
    users: [
      { id: "usr_1", email: "alice@example.com", plan: "Pro", credits_left: 85 },
      { id: "usr_2", email: "bob@example.com", plan: "Free", credits_left: 3 },
      { id: "usr_3", email: "team@acme.io", plan: "Business", credits_left: 950 },
    ],
    live: false,
  };
}

export default async function AdminDashboard() {
  const { statsData, users, live } = await getAdminData();

  const stats = [
    { label: "Total Users", value: statsData.total_users.toLocaleString() },
    { label: "Pro Subscribers", value: statsData.pro_subscribers.toLocaleString() },
    { label: "AI/OCR Credits Today", value: statsData.ai_credits_used_today.toLocaleString() },
    { label: "Cloud Storage Used", value: `${statsData.storage_used_gb} GB` },
  ];

  return (
    <main style={{ maxWidth: 960, margin: "40px auto", padding: "0 20px" }}>
      <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 8 }}>
        <h1 style={{ fontSize: 28, margin: 0 }}>PDF & CamScanner SaaS Admin</h1>
        <span style={{ fontSize: 12, padding: "4px 10px", borderRadius: 999, background: live ? "#dcfce7" : "#fef3c7", color: live ? "#166534" : "#92400e" }}>
          {live ? "Live API Connected" : "Sample Data (Backend Offline)"}
        </span>
      </div>
      <p style={{ color: "#64748b", marginBottom: 32 }}>
        Monitor mobile app users (Android & iOS), subscriptions, and cloud AI/OCR usage.
      </p>

      <div style={{ display: "grid", gridTemplateColumns: "repeat(auto-fit, minmax(200px, 1fr))", gap: 16, marginBottom: 32 }}>
        {stats.map((s) => (
          <div key={s.label} style={{ background: "#fff", padding: 20, borderRadius: 10, border: "1px solid #e2e8f0" }}>
            <div style={{ fontSize: 13, color: "#64748b" }}>{s.label}</div>
            <div style={{ fontSize: 24, fontWeight: 700, marginTop: 6 }}>{s.value}</div>
          </div>
        ))}
      </div>

      <section style={{ background: "#fff", borderRadius: 10, border: "1px solid #e2e8f0", padding: 20 }}>
        <h2 style={{ fontSize: 18, marginTop: 0 }}>Recent Users</h2>
        <table style={{ width: "100%", borderCollapse: "collapse", textAlign: "left" }}>
          <thead>
            <tr style={{ borderBottom: "1px solid #e2e8f0", color: "#64748b", fontSize: 13 }}>
              <th style={{ padding: "10px 8px" }}>ID</th>
              <th style={{ padding: "10px 8px" }}>Email</th>
              <th style={{ padding: "10px 8px" }}>Plan</th>
              <th style={{ padding: "10px 8px" }}>Credits Left</th>
            </tr>
          </thead>
          <tbody>
            {users.map((u) => (
              <tr key={u.id} style={{ borderBottom: "1px solid #f1f5f9" }}>
                <td style={{ padding: "10px 8px", fontFamily: "monospace" }}>{u.id}</td>
                <td style={{ padding: "10px 8px" }}>{u.email}</td>
                <td style={{ padding: "10px 8px" }}>{u.plan}</td>
                <td style={{ padding: "10px 8px" }}>{u.credits_left}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </section>
    </main>
  );
}
