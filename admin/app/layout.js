export const metadata = {
  title: "PDF & Scanner SaaS Admin",
  description: "Manage users, subscriptions, and AI/OCR credits",
};

export default function RootLayout({ children }) {
  return (
    <html lang="en">
      <body style={{ fontFamily: "system-ui, sans-serif", margin: 0, background: "#f8fafc", color: "#0f172a" }}>
        {children}
      </body>
    </html>
  );
}
