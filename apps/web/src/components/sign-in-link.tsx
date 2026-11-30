import { Link } from "@tanstack/react-router";
import { useTranslation } from "react-i18next";
import { Button } from "@/components/ui/button";

// Every signed-out « Se connecter »: the instance's notice comes first (routes/consent.tsx), then
// the sign-in, back on `returnTo`.
export function SignInLink({ returnTo, className }: { returnTo: string; className?: string }) {
  const { t } = useTranslation();
  return (
    <Button asChild className={className}>
      <Link to="/consent" search={{ returnTo }}>
        {t("home.signIn")}
      </Link>
    </Button>
  );
}
