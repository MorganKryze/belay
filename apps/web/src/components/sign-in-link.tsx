import { Link } from "@tanstack/react-router";
import { useTranslation } from "react-i18next";
import { Button } from "@/components/ui/button";

// Every signed-out « Se connecter »: the instance's notice comes first (routes/consent.tsx), then
// the sign-in, back on `returnTo`. Beside it, the way to join for a person with no account.
export function SignInLink({ returnTo, className }: { returnTo: string; className?: string }) {
  const { t } = useTranslation();
  return (
    <>
      <Button asChild className={className}>
        <Link to="/consent" search={{ returnTo }}>
          {t("home.signIn")}
        </Link>
      </Button>
      <Link
        to="/join"
        className="inline-flex min-h-11 items-center self-start font-medium text-primary underline dark:text-primary-ink"
      >
        {t("home.noAccount")}
      </Link>
    </>
  );
}
